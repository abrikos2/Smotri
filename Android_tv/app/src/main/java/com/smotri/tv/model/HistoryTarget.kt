package com.smotri.tv.model

internal sealed interface HistoryTarget {
    data class Liberty(val uuid: String) : HistoryTarget
    data class Yummy(val video: Int) : HistoryTarget
    data class Go(val anime: Int) : HistoryTarget
}

// History belongs to the stream being watched, even when the card came from another catalog.
internal fun PlaybackOption.historyTarget(options: List<PlaybackOption>): HistoryTarget? {
    val parts = id.split(':')
    val number = parts.getOrNull(1)?.toIntOrNull()?.takeIf { it > 0 }
    return when {
        providerId == PlaybackProviderID.ANILIBERTY && parts.first() == "aniliberty" ->
            parts.getOrNull(2)?.takeIf {
                runCatching { java.util.UUID.fromString(it).toString().equals(it, true) }.getOrDefault(false)
            }?.let(HistoryTarget::Liberty)
        providerId == PlaybackProviderID.ANIMEGO && parts.first() == "animego" -> number?.let(HistoryTarget::Go)
        providerId == PlaybackProviderID.YUMMY && parts.first() == "yummy" -> number?.let(HistoryTarget::Yummy)
        providerId == PlaybackProviderID.YUMMY && parts.first() == "cvh" && number != null -> {
            val identity = dubbingIdentity(studio) ?: return null
            options.singleOrNull { it.id.startsWith("yummy:") && it.yummyEpisode == number &&
                dubbingIdentity(it.studio) == identity }?.historyTarget(emptyList())
        }
        else -> null
    }
}
