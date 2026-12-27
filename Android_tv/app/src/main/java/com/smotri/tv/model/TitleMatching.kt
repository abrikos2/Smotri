package com.smotri.tv.model

import java.text.Normalizer
import java.util.Locale

private val marks = Regex("\\p{M}+")
private val separators = Regex("[^\\p{L}\\p{N}]+")
private fun fold(value: String) = Normalizer.normalize(value.lowercase(Locale.ROOT), Normalizer.Form.NFD)
    .replace(marks, "")
fun matchKey(value: String) = fold(value).filter(Char::isLetterOrDigit)
private fun words(value: String) = fold(value).split(separators).filter(String::isNotEmpty).toSet()

fun releaseSearchQueries(query: String): List<String> {
    val term = query.trim()
    val plain = term.trim { it in "!\"#%&'()*,-./:;?@[\\]_{}«»…“”–—" }.trim()
    return listOf(term, plain.replaceFirstChar { it.uppercase() }, plain).filter { it.isNotBlank() }.distinct()
}

fun catalogLookupNames(names: List<String>) = names.map { it.trim() }.filter { it.length in 3..200 }
    .distinctBy(::matchKey).take(4)

// Search relevance never establishes a playback match.
fun titleSearchScore(query: String, names: List<String>): Int {
    val q = matchKey(query)
    if (q.isEmpty()) return 0
    val terms = words(query)
    return names.maxOfOrNull { name ->
        val n = matchKey(name)
        when {
            n.isEmpty() -> 0
            n == q -> 10000
            n.startsWith(q) -> 8000 - minOf(1000, n.length - q.length)
            q in n -> 6000 - minOf(1000, n.length - q.length)
            else -> {
                val parts = words(name)
                if (terms.isNotEmpty() && parts.containsAll(terms)) 5000 - minOf(1000, parts.size - terms.size)
                else similarity(q.take(160), n.take(160))
            }
        }
    } ?: 0
}

private fun similarity(a: String, b: String): Int {
    val row = IntArray(b.length + 1) { it }
    for (i in a.indices) {
        var diagonal = row[0]
        row[0] = i + 1
        for (j in b.indices) {
            val top = row[j + 1]
            row[j + 1] = minOf(top + 1, row[j] + 1, diagonal + if (a[i] == b[j]) 0 else 1)
            diagonal = top
        }
    }
    val length = maxOf(a.length, b.length)
    return (length - row.last()) * 3000 / length
}

val CatalogTitleMetadata.key: String get() = "$provider:$providerId"
val CatalogTitleMetadata.stableKey: String
    get() = if (provider == PlaybackProviderID.ANIMEGO) "$provider:${providerId.substringAfterLast('-')}" else key

private fun CatalogTitleMetadata.sharesName(other: CatalogTitleMetadata): Boolean =
    identityNames.any { it in other.identityNames }

fun CatalogTitleMetadata.confirmsIdentity(other: CatalogTitleMetadata): Boolean {
    if (year != null && other.year != null && year != other.year) return false
    if (shikimoriId != null && other.shikimoriId != null) return shikimoriId == other.shikimoriId
    if (year != null && year == other.year && sharesName(other)) return true
    if (provider == other.provider || provider == PlaybackProviderID.ANIMEGO ||
        other.provider == PlaybackProviderID.ANIMEGO) return false
    // AniLiberty + YummyAnime only. Two independent exact identifiers can supply a missing year.
    val slug = alias?.let(::matchKey) ?: return false
    return slug.length >= 8 && slug == other.alias?.let(::matchKey) &&
        ((year != null && year == other.year) || (titleKey.length >= 5 && titleKey == other.titleKey))
}

fun CatalogTitleMetadata.representsSameSearchTitle(other: CatalogTitleMetadata): Boolean {
    if (provider == other.provider) return false
    if (shikimoriId != null && other.shikimoriId != null) return shikimoriId == other.shikimoriId
    if (year != null && other.year != null) {
        if (year != other.year) return false
        if (confirmsIdentity(other)) return true
    }
    return titleKey.length >= 5 && titleKey == other.titleKey
}

data class Suggestion(
    val metadata: CatalogTitleMetadata, val card: TitleCardItem,
    val episode: Double? = null, val genres: List<String> = emptyList()
)

fun AniLibertyRelease.suggestion() = Suggestion(
    CatalogTitleMetadata(PlaybackProviderID.ANILIBERTY, id.toString(), name.main, name.english,
        alias = alias, year = year, shikimoriId = shikimori?.id, posterUrl = posterUrl, description = description),
    card(), latestEpisodeNumber, genreNames
)

fun AnimeGoTitle.suggestion(episode: Double? = null) = Suggestion(
    CatalogTitleMetadata(PlaybackProviderID.ANIMEGO, path, title, english, year = year,
        posterUrl = posterUrl, websiteUrl = pageUrl),
    TitleCardItem(path, title, year, posterUrl, PlaybackProviderID.ANIMEGO,
        listOfNotNull(year, genres.firstOrNull(), episode?.let { "Серия ${it.episodeLabel()}" }).joinToString(" • ")),
    episode, genres
)

fun YummyTitle.suggestion(episode: Double? = null) = Suggestion(
    CatalogTitleMetadata(PlaybackProviderID.YUMMY, id.toString(), title, originalTitle,
        otherTitles.orEmpty() + listOfNotNull(japanese), alias, year, remoteIds?.shikimoriId,
        posterUrl, description, pageUrl),
    TitleCardItem(id.toString(), title, year, posterUrl, PlaybackProviderID.YUMMY,
        listOfNotNull(year, genres?.firstOrNull()?.title, episode?.let { "Серия ${it.episodeLabel()}" }).joinToString(" • "),
        shikimoriId = remoteIds?.shikimoriId),
    episode, genres.orEmpty().map { it.title }
)

data class SearchGroup(val primary: Suggestion, val members: List<Suggestion>) {
    val playbackPrimary get() = members.firstOrNull { it.metadata.provider == PlaybackProviderID.ANILIBERTY } ?: primary

    fun card(): TitleCardItem {
        val route = playbackPrimary.card
        val allMembers = listOf(primary) + members
        val providers = allMembers.sortedBy { PlaybackProviderID.priority(it.metadata.provider) }
            .map { it.metadata.provider }
            .distinct()
            .joinToString(" · ")
        return primary.card.copy(
            id = route.id, source = route.source, posterUrl = route.posterUrl ?: primary.card.posterUrl,
            updated = null, shikimoriId = route.shikimoriId ?: primary.card.shikimoriId,
            subtitle = listOfNotNull(primary.metadata.year, primary.metadata.originalTitle, providers).joinToString(" • ")
        )
    }
}

fun groupedSearchSuggestions(input: List<Suggestion>, query: String): List<SearchGroup> {
    val ranked = input.distinctBy { it.metadata.key }
        .map { it to titleSearchScore(query, it.metadata.lookupNames) }
        .sortedWith(compareByDescending<Pair<Suggestion, Int>> { it.second }
            .thenBy { PlaybackProviderID.priority(it.first.metadata.provider) })
        .map { it.first }

    // A pairing must be unique in both directions. An alias cannot bridge two different seasons.
    val matches = ranked.associate { item ->
        item.metadata.key to ranked.filter { item.metadata.representsSameSearchTitle(it.metadata) }
            .groupBy { it.metadata.provider }.mapValues { it.value.singleOrNull()?.metadata?.key }
    }
    fun paired(a: CatalogTitleMetadata, b: CatalogTitleMetadata): Boolean =
        matches[a.key]?.get(b.provider) == b.key && matches[b.key]?.get(a.provider) == a.key

    val used = mutableSetOf<String>()
    return buildList {
        for (first in ranked) {
            if (!used.add(first.metadata.key)) continue
            val members = mutableListOf(first)
            for (candidate in ranked) {
                if (candidate.metadata.key in used) continue
                if (members.all { paired(it.metadata, candidate.metadata) }) {
                    members.add(candidate)
                    used.add(candidate.metadata.key)
                }
            }
            add(SearchGroup(first, members))
        }
    }
}

class FeedIdentityIndex {
    private val byId = mutableMapOf<String, Int>()
    private val originals = mutableMapOf<Int, CatalogTitleMetadata>()
    private val matches = mutableMapOf<String, MutableSet<Int>>()

    fun insert(item: CatalogTitleMetadata, index: Int): Int? {
        byId[item.stableKey]?.let { return it }
        val keys = item.lookupNames.map(::matchKey).filter { it.length >= 5 }.toMutableSet()
        item.shikimoriId?.let { keys.add("shiki:$it") }
        val existing = keys.flatMap { matches[it].orEmpty() }.distinct().singleOrNull {
            val previous = originals.getValue(it)
            (previous.year == null || item.year == null || item.year == previous.year) &&
                previous.representsSameSearchTitle(item)
        }
        byId[item.stableKey] = existing ?: index
        if (existing == null) {
            originals[index] = item
            keys.forEach { matches.getOrPut(it) { mutableSetOf() }.add(index) }
        }
        return existing
    }
}

fun interleavedFeed(groups: List<List<Suggestion>>): List<Suggestion> {
    val index = FeedIdentityIndex()
    val result = mutableListOf<Suggestion>()
    val covers = mutableMapOf<Int, String>()
    for (position in 0 until (groups.maxOfOrNull { it.size } ?: 0)) {
        for (group in groups) {
            val item = group.getOrNull(position) ?: continue
            val existing = index.insert(item.metadata, result.size)
            val slot = existing ?: result.size
            if (item.metadata.provider == PlaybackProviderID.ANILIBERTY) {
                item.card.posterUrl?.let { covers[slot] = it }
            }
            if (existing == null) result.add(item)
            else if ((item.episode ?: 0.0) > (result[existing].episode ?: 0.0)) result[existing] = item
        }
    }
    return result.mapIndexed { slot, item ->
        covers[slot]?.let { item.copy(card = item.card.copy(posterUrl = it)) } ?: item
    }
}
