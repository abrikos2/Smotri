package com.smotri.tv.model

/** A studio can have several players, and several resolutions can belong to one player. */
internal data class PlayerChoiceStatus(val option: PlaybackOption, val available: Boolean?)
internal data class StudioStatus(val group: VoiceGroup, val players: List<PlayerChoiceStatus>) {
    val working = players.count { it.available == true }
    val failed = players.filter { it.available == false }
    val playable = players.filter { it.available != false }
}

internal fun VoiceGroup.availability(
    currentId: String?, failed: Set<String>, tests: Map<String, Boolean>
): StudioStatus {
    fun availability(option: PlaybackOption) = if (option.id in failed) false else tests[option.id]
    val choices = variants.groupBy { Triple(it.providerId, it.playerName, it.engine) }.values.map { variants ->
        // Do not discard a player just because its highest resolution is unavailable.
        val choice = variants.firstOrNull { it.id == currentId && availability(it) != false }
            ?: variants.firstOrNull { availability(it) == true }
            ?: variants.firstOrNull { availability(it) == null }
            ?: variants.first()
        PlayerChoiceStatus(choice, availability(choice))
    }
    return StudioStatus(this, choices)
}
