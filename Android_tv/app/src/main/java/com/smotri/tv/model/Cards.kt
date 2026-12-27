package com.smotri.tv.model

import java.time.OffsetDateTime
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

fun Double.episodeLabel() = toString().removeSuffix(".0")

val AniLibertyRelease.seriesLabel: String?
    get() = (latestEpisodeNumber ?: episodesTotal?.toDouble())?.let {
        if (it == 1.0) "1" else "1-${it.episodeLabel()}"
    }

val AniLibertyRelease.yearSeason: String
    get() = listOfNotNull(year, season?.description?.lowercase()).joinToString(" ")

fun AniLibertyRelease.card() = TitleCardItem(
    id = id.toString(),
    title = name.main,
    year = year,
    posterUrl = posterUrl,
    source = PlaybackProviderID.ANILIBERTY,
    subtitle = listOfNotNull(
        yearSeason.takeIf { it.isNotEmpty() },
        genreNames.firstOrNull(),
        seriesLabel?.let { "Серии: $it" }
    ).joinToString(" • "),
    updated = freshAt, shikimoriId = shikimori?.id
)

private val ru = Locale.forLanguageTag("ru")
private val clockFormat = DateTimeFormatter.ofPattern("HH:mm", ru)
private val dateFormat = DateTimeFormatter.ofPattern("d MMMM", ru)
private val yearFormat = DateTimeFormatter.ofPattern("d MMMM yyyy", ru)

internal fun updateLabel(raw: String, zone: ZoneId = ZoneId.systemDefault(), today: LocalDate = LocalDate.now(zone)): String? =
    runCatching {
        val date = OffsetDateTime.parse(raw).atZoneSameInstant(zone)
        val day = when (date.toLocalDate()) {
            today -> "сегодня"
            today.minusDays(1) -> "вчера"
            else -> date.format(if (today.year == date.year) dateFormat else yearFormat)
        }
        "Обновлён $day в ${date.format(clockFormat)}"
    }.getOrNull()

fun TitleCardItem.descriptionLine() = listOfNotNull(
    subtitle.ifBlank { null }, updated?.let { updateLabel(it) }
).joinToString(" • ")

fun WatchProgress.card() = TitleCardItem(
    id = sourceId ?: releaseId.toString(), title = title, posterUrl = poster, year = titleYear,
    source = source, shikimoriId = shikimoriId,
    subtitle = "Серия ${episodeNumber.episodeLabel()}",
    progress = if (duration > 0) (position / duration).toFloat().coerceIn(0f, 1f) else 0f
)
