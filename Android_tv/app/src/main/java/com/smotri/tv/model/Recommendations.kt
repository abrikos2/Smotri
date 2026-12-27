package com.smotri.tv.model

/** An episode count must not turn a single long series into many independent votes. */
internal data class ViewedTitle(val source: String, val id: String, val genres: List<String>)

internal fun List<WatchProgress>.viewedTitles(): List<ViewedTitle> {
    val records = filterNot { it.hidden }.groupBy { it.libraryKey }
    return groupedLibrary(records.values.map { it.first().card() }).map { cards ->
        val genres = cards.firstNotNullOfOrNull { card ->
            records[card.libraryKey]?.firstNotNullOfOrNull { it.genreNames?.takeIf(String::isNotBlank) }
        }.orEmpty().lines().map(String::trim).filter(String::isNotBlank)
        val primary = cards.firstOrNull { it.source == PlaybackProviderID.ANILIBERTY } ?: cards.first()
        ViewedTitle(primary.source, primary.id, genres)
    }
}

internal fun mostFrequentGenres(history: List<List<String>>, limit: Int = 3): List<String> {
    if (limit < 1) return emptyList()
    val counts = linkedMapOf<String, Int>()
    for (row in history) {
        row.filter(String::isNotBlank).distinct().forEach { counts[it] = (counts[it] ?: 0) + 1 }
    }
    return counts.keys.sortedByDescending { counts[it] }.take(limit)
}

private val sequel = Regex(
    """(?i)(?:^|[\s.:(\[,–—-])(?:(?:сезон|season|тв|часть|part|cour|stage|s)\s*[-.№#]?\s*0?(?:[2-9]|[1-9]\d+)|(?:[2-9]|[1-9]\d+)(?:-й|-я|nd|rd|th)?\s+(?:сезон|season|часть|part|cour|stage)|финал|продолжение|ова|ova|after story|the final|второй залп)\b"""
)
private val namedSeason = Regex(
    """(?i)\b(?:(?:втор|трет|четверт|пят|шест|седьм|восьм|девят|десят|последн|финальн)(?:ой|ий|ый|ая|яя)|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|final)\s+(?:season|part|cour|stage|сезон|часть|акт)\b"""
)
private val numeral = Regex("""(?:\s|:)(?:II|III|IV|V|VI|VII|VIII|IX|[2-9])(?:$|[.!:)\]–—-])""")
private val serialNumber = Regex("""(?i)(?:№|номер|no\.?)\s*\d+$""")

internal fun distinctRecommendations(
    candidates: List<Suggestion>, excluding: List<CatalogTitleMetadata> = emptyList()
): List<Suggestion> {
    val shown = mutableSetOf<String>()
    fun keys(meta: CatalogTitleMetadata): Set<String> = buildSet {
        add(meta.stableKey)
        meta.shikimoriId?.let { add("shiki:$it") }
        for (name in meta.names) {
            val root = matchKey(name.substringBefore(": "))
            if (root.length >= 6) add(root)
            val full = matchKey(name)
            if (full.length >= 3) add(full)
        }
    }
    excluding.forEach { shown.addAll(keys(it)) }
    return candidates.filter { item ->
        val metadata = item.metadata
        if (metadata.names.any { name ->
            !serialNumber.containsMatchIn(name.trim()) && (sequel.containsMatchIn(name) ||
                numeral.containsMatchIn(name) || namedSeason.containsMatchIn(name))
        }) return@filter false
        val ids = keys(metadata)
        if (ids.any { it in shown }) return@filter false
        shown.addAll(ids)
        true
    }
}
