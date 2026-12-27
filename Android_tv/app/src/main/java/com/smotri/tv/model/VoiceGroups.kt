package com.smotri.tv.model

import kotlinx.serialization.Serializable

private val voicePrefix = Regex("""^(озвучка|озвучивание|студия озвучки|dubbing)\s*[:–—-]?\s+""", RegexOption.IGNORE_CASE)
private val playerPrefix = Regex("""^(плеер|player)\s*[:–—-]?\s+""", RegexOption.IGNORE_CASE)
private val spaces = Regex("""\s+""")

fun dubbingDisplayName(label: String): String {
    val name = label.substringBefore(" · ").trim().replace(voicePrefix, "").replace(spaces, " ").trim()
    return when (matchKey(name)) {
        "anilibria", "aniliberty", "анилибрия", "анилиберти" -> "AniLiberty"
        "anistar", "анистар" -> "AniStar"
        "anidub", "анидаб" -> "AniDUB"
        "anifilm", "анифильм" -> "AniFilm"
        "animevost", "анимевост" -> "AnimeVost"
        "studioband" -> "Studio Band"
        "shiza", "shizaproject" -> "SHIZA Project"
        "dreamcast" -> "Dream Cast"
        "субтитры", "subtitles" -> "Субтитры"
        "", "озвучка", "dubbing", "плеер", "cvh" -> "Неизвестная озвучка"
        else -> name
    }
}

fun dubbingIdentity(label: String): String? =
    dubbingDisplayName(label).takeUnless { it == "Неизвестная озвучка" }?.let(::matchKey)

fun normalizedPlayerName(raw: String): String {
    val name = raw.trim().replace(playerPrefix, "").trim()
    return when (matchKey(name)) {
        "kodik" -> "Kodik"
        "cvh" -> "CVH"
        "alloha" -> "Alloha"
        "aniboom" -> "AniBoom"
        "sibnet" -> "Sibnet"
        else -> name.ifBlank { "Неизвестный плеер" }
    }
}

val PlaybackOption.historyVoice get() = when (providerId) {
    PlaybackProviderID.ANILIBERTY -> null
    PlaybackProviderID.YUMMY -> "YummyAnime · $label"
    else -> label
}

fun orderedPlaybackOptions(input: List<PlaybackOption>): List<PlaybackOption> {
    val distinct = input.distinctBy { it.id }
    val voices = distinct.map { it.voiceKey }.distinct().withIndex().associate { it.value to it.index }
    return distinct.sortedWith(compareBy<PlaybackOption> { PlaybackProviderID.priority(it.providerId) }
        .thenBy { voices[it.voiceKey] }.thenByDescending { it.quality ?: 0 })
}

data class VoiceGroup(val id: String, val name: String, val variants: List<PlaybackOption>) {
    fun menuOptions(failed: Set<String> = emptySet(), verified: Set<String> = emptySet()) =
        variants.groupBy { listOf(it.providerId, matchKey(it.playerName), it.engine, it.quality ?: 0) }.values.map {
            options -> options.minBy { if (it.id in verified) 0 else if (it.id in failed) 2 else 1 }
        }

    fun preferred(failed: Set<String> = emptySet(), verified: Set<String> = emptySet()): PlaybackOption? {
        val native = variants.filter { it.id !in failed }
        return native.firstOrNull { it.id in verified } ?: native.firstOrNull { it.engine == "directMedia" }
            ?: native.firstOrNull()
    }
}

fun playbackVoiceGroups(options: List<PlaybackOption>) =
    orderedPlaybackOptions(options).groupBy { it.voiceKey }.map { (id, items) ->
        VoiceGroup(id, dubbingDisplayName(items.first().studio), items)
    }

fun playbackCandidates(preferred: PlaybackOption, options: List<PlaybackOption>, failed: Set<String>,
    allowOtherVoices: Boolean): List<PlaybackOption> {
    val eligible = orderedPlaybackOptions(options).filter { it.id !in failed }
    val (same, other) = eligible.partition { it.voiceKey == preferred.voiceKey }
    val alternatives = if (preferred.location is PlaybackLocation.Cvh) same.sortedBy {
        it.providerId != preferred.providerId
    } else same
    return (listOfNotNull(preferred.takeIf { it.id !in failed }) + alternatives + if (allowOtherVoices) other else emptyList())
        .distinctBy { it.id }
}

@Serializable
data class VoicePreference(val studio: String, val provider: String, val player: String, val quality: Int?) {
    fun match(options: List<PlaybackOption>): PlaybackOption? = options.filter { it.voiceKey == studio }
        .minWithOrNull(compareBy<PlaybackOption> { it.providerId != provider }
            .thenBy { it.playerName != player }.thenBy { it.quality != quality })
}

fun PlaybackOption.preference() = VoicePreference(voiceKey, providerId, playerName, quality)

fun PlaybackOption.samePlayer(other: PlaybackOption) = voiceKey == other.voiceKey &&
    providerId == other.providerId && playerName == other.playerName && engine == other.engine

fun PlaybackOption.qualitiesIn(options: List<PlaybackOption>) =
    options.filter { samePlayer(it) && it.quality != null }.distinctBy { it.quality }.sortedByDescending { it.quality }


@Serializable
data class PlaybackPriorities(val voices: List<String> = emptyList(), val players: List<String> = emptyList()) {
    val enabled: Boolean get() = voices.isNotEmpty() || players.isNotEmpty()
    fun ordered(options: List<PlaybackOption>): List<PlaybackOption> {
        if (!enabled) return options
        val names = voices.mapNotNull(::dubbingIdentity)
        val engines = players.map(::normalizedPlayerName)
        fun List<String>.rank(key: String) = indexOf(key).takeIf { it >= 0 } ?: size
        return options.sortedWith(compareBy<PlaybackOption> { names.rank(it.voiceKey) }
            .thenBy { engines.rank(normalizedPlayerName(it.playerName)) })
    }
}
