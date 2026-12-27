package com.smotri.tv.model

import com.smotri.tv.network.animeGoId
import com.smotri.tv.playback.TitleSession

const val COMPLETION_THRESHOLD = 0.90

val WatchProgress.completed: Boolean
    get() = duration.isFinite() && duration > 0 && position >= duration * COMPLETION_THRESHOLD

val WatchProgress.resumeMs: Long
    get() = if (completed || !position.isFinite() || position <= 0) 0 else (position * 1000).toLong()

fun titleNumber(provider: String, id: String): Int =
    if (provider == PlaybackProviderID.ANIMEGO) animeGoId(id) else id.toInt().also { require(it > 0) }

fun libraryKey(source: String, id: String): String =
    if (source == PlaybackProviderID.ANIMEGO) "$source:${id.substringAfterLast('-')}" else "$source:$id"

val TitleCardItem.libraryKey get() = libraryKey(source, id)
val WatchProgress.libraryKey get() = libraryKey(source, sourceId ?: releaseId.toString())

private fun sameTitle(a: TitleCardItem, b: TitleCardItem): Boolean {
    if (a.source == b.source) return a.libraryKey == b.libraryKey
    if (a.year != null && b.year != null && a.year != b.year) return false
    if (a.shikimoriId != null && b.shikimoriId != null) return a.shikimoriId == b.shikimoriId
    val name = matchKey(a.title)
    return name.length >= 5 && name == matchKey(b.title)
}

/** Input is most recent first. Keep episode records intact even when the shelf shows just one card. */
fun groupedLibrary(input: List<TitleCardItem>): List<List<TitleCardItem>> {
    val items = input.distinctBy { it.libraryKey }
    val candidates = mutableMapOf<String, MutableList<TitleCardItem>>()
    fun keys(card: TitleCardItem) = listOfNotNull(
        card.shikimoriId?.let { "shiki:$it" }, matchKey(card.title).takeIf { it.length >= 5 }
    )
    items.forEach { card -> keys(card).forEach { candidates.getOrPut(it) { mutableListOf() } += card } }
    val matches = items.associate { card ->
        card.libraryKey to keys(card).flatMap { candidates[it].orEmpty() }.distinctBy { it.libraryKey }
            .filter { it.source != card.source && sameTitle(it, card) }.groupBy { it.source }
            .mapValues { it.value.singleOrNull() }
    }
    fun paired(a: TitleCardItem, b: TitleCardItem) =
        matches[a.libraryKey]?.get(b.source) == b && matches[b.libraryKey]?.get(a.source) == a
    val used = mutableSetOf<String>()
    return buildList {
        items.forEach { first ->
            if (!used.add(first.libraryKey)) return@forEach
            val group = mutableListOf(first)
            for (other in matches[first.libraryKey].orEmpty().values.filterNotNull()) {
                if (other.libraryKey !in used && group.all { paired(it, other) }) {
                    group.add(other)
                    used.add(other.libraryKey)
                }
            }
            add(group)
        }
    }
}

fun List<TitleCardItem>.preferredCard(): TitleCardItem {
    val card = first()
    return card.copy(
        posterUrl = firstOrNull { it.source == PlaybackProviderID.ANILIBERTY }?.posterUrl
            ?: firstNotNullOfOrNull { it.posterUrl },
        shikimoriId = firstNotNullOfOrNull { it.shikimoriId }
    )
}

fun List<WatchProgress>.historyCards(): List<TitleCardItem> =
    groupedLibrary(filterNot { it.hidden }.distinctBy { it.libraryKey }.map { it.card() }).map { it.preferredCard() }

/** Continue is ordered by the last playback, independently of opening details for a different title. */
fun List<WatchProgress>.continueWatchingCards(): List<TitleCardItem> {
    val latest = filterNot { it.hidden }.distinctBy { it.libraryKey }
    val records = latest.associateBy { it.libraryKey }
    return groupedLibrary(latest.map { it.card() }).mapNotNull { group ->
        val item = group.preferredCard()
        val progress = records.getValue(item.libraryKey)
        if (progress.resumeMs <= 0) null else item.copy(
            subtitle = "Вы остановились на ${progress.episodeNumber.episodeLabel()} серии", progress = 0f)
    }
}

/** Include progress saved on older TV versions even before a details card is visited again. */
fun List<TitleVisit>.recentCards(history: List<WatchProgress>): List<TitleCardItem> {
    val latest = history.distinctBy { it.libraryKey }.associateBy { it.libraryKey }
    val visits = map { visit ->
        val progress = latest[visit.card.libraryKey] ?: return@map visit
        val poster = visit.card.posterUrl?.takeUnless { it.contains("/episode/") } ?: progress.poster
        visit.copy(card = visit.card.copy(posterUrl = poster), openedAt = maxOf(visit.openedAt, progress.updatedAt))
    }
    val known = visits.mapTo(mutableSetOf()) { it.card.libraryKey }
    val legacy = history.filter { known.add(it.libraryKey) }.map {
        TitleVisit(it.card().copy(progress = 0f), it.updatedAt, it.hidden)
    }
    val cards = (visits + legacy).filterNot { it.hidden }.sortedByDescending { it.openedAt }.map { it.card }
    return groupedLibrary(cards).map { it.preferredCard() }
}

fun TitleSession.records(history: List<WatchProgress>): List<WatchProgress> {
    val ids = identities.map { it.stableKey }.toSet()
    return history.filter {
        it.libraryKey in ids || (shikimoriId != null && shikimoriId == it.shikimoriId &&
            (metadata.year == null || it.titleYear == null || it.titleYear == metadata.year))
    }
}

fun TitleSession.matches(card: TitleCardItem) = identities.any { it.stableKey == card.libraryKey } ||
    (shikimoriId != null && shikimoriId == card.shikimoriId &&
        (metadata.year == null || card.year == null || card.year == metadata.year))

enum class BookmarkCategory(val label: String, val listId: Int?) {
    FAVORITES("Любимые", null), WATCHING("Смотрю", 0), PLANNED("В планах", 1),
    WATCHED("Просмотрено", 2), PAUSED("Отложено", 5), DROPPED("Брошено", 3)
}

// A title can be starred and belong to a collection on two services at the same time.
fun favoriteShelf(cards: List<TitleCardItem>): List<TitleCardItem> =
    groupedLibrary(cards).map { it.preferredCard() }

// Reuse confirmed artwork across shelves without changing the route, position or source.
internal class LibertyCovers(cards: List<TitleCardItem>) {
    private val releases = cards.filter { it.source == PlaybackProviderID.ANILIBERTY && it.posterUrl != null }
        .distinctBy { it.libraryKey }
    private val byID = releases.filter { it.shikimoriId != null }.groupBy { it.shikimoriId }
    private val byName = releases.groupBy { matchKey(it.title) }

    fun apply(card: TitleCardItem): TitleCardItem {
        if (card.source == PlaybackProviderID.ANILIBERTY) return card
        val matches = card.shikimoriId?.let { byID[it] } ?: byName[matchKey(card.title)]
        val release = matches?.singleOrNull { sameTitle(it, card) &&
            (it.shikimoriId != null && it.shikimoriId == card.shikimoriId ||
                it.year != null && it.year == card.year) } ?: return card
        return card.copy(posterUrl = release.posterUrl)
    }
}
