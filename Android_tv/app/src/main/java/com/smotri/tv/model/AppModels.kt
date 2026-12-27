package com.smotri.tv.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class CatalogTitleMetadata(
    val provider: String,
    val providerId: String,
    val title: String,
    val originalTitle: String? = null,
    val alternateTitles: List<String> = emptyList(),
    val alias: String? = null,
    val year: Int? = null,
    val shikimoriId: Int? = null,
    val posterUrl: String? = null,
    val description: String? = null,
    val websiteUrl: String? = null
) {
    val names: List<String>
        get() = listOfNotNull(title, originalTitle) + alternateTitles

    val lookupNames: List<String>
        get() = names + listOfNotNull(alias)

    @kotlinx.serialization.Transient
    internal val titleKey = matchKey(title)
    @kotlinx.serialization.Transient
    internal val identityNames = names.map(::matchKey).filter { it.length >= 5 }.toSet()
}

/**
 * Единый формат серии независимо от провайдера.
 */
@Serializable
data class CatalogEpisode(
    val id: String,
    val number: Double,
    val options: List<PlaybackOption> = emptyList(),
    val opening: PlaybackSkipMarkers? = null,
    val ending: PlaybackSkipMarkers? = null,
    val listedProviders: List<String> = emptyList(),
    val placeholder: Boolean = false
) {
    val displayTitle: String
        get() = "Серия ${number.episodeLabel()}"

    fun mergedWith(additional: CatalogEpisode): CatalogEpisode {
        val knownIds = options.map { it.id }.toMutableSet()
        val mergedOptions = options + additional.options.filter { knownIds.add(it.id) }
        return copy(
            options = mergedOptions,
            opening = this.opening ?: additional.opening,
            ending = this.ending ?: additional.ending,
            listedProviders = (listedProviders + additional.listedProviders).distinct(),
            placeholder = this.placeholder && additional.placeholder
        )
    }
}

/** All sources must resolve to a media URL suitable for Media3 before playback. */
@Serializable
sealed class PlaybackLocation {
    @Serializable @SerialName("direct")
    data class Direct(val url: String) : PlaybackLocation()

    @Serializable @SerialName("cvh")
    data class Cvh(val url: String) : PlaybackLocation()

    @Serializable @SerialName("aniBoom")
    data class AniBoom(val url: String, val catalogPage: String? = null) : PlaybackLocation()

    @Serializable @SerialName("kodik")
    data class Kodik(val url: String, val catalogPage: String, val episode: Int) : PlaybackLocation()
}

/**
 * Вариант воспроизведения серии.
 */
@Serializable
data class PlaybackOption(
    val id: String,
    val source: String,
    val label: String,
    val location: PlaybackLocation,
    val providerId: String,
    val studio: String,
    val quality: Int? = null,
    val playerName: String,
    val yummyAnimeId: Int? = null,
    val yummyEpisode: Int? = null,
    val remoteEpisode: Int? = null,
    val remoteTranslation: Int? = null,
    val skipMarkers: PlaybackSkipMarkers? = null
) {
    val qualityLabel: String
        get() = quality?.let { "${it}p" } ?: "Авто"

    val voiceKey: String
        get() = dubbingIdentity(studio) ?: "$providerId:$id"

    val engine: String
        get() = when (location) {
            is PlaybackLocation.Direct -> "directMedia"
            is PlaybackLocation.Cvh -> "cvh"
            is PlaybackLocation.AniBoom -> "aniBoom"
            is PlaybackLocation.Kodik -> "kodik"
        }
}

/**
 * Маркеры пропуска опенинга/эндинга.
 */
@Serializable
data class PlaybackSkipMarkers(
    val opening: PlaybackSegment? = null,
    val ending: PlaybackSegment? = null,
    val credits: List<PlaybackSegment> = emptyList()
) {
    val hasMarkers: Boolean
        get() = opening != null || ending != null || credits.isNotEmpty()
}

@Serializable
data class PlaybackSegment(
    val start: Double?,
    val stop: Double?
)

/**
 * Идентификатор провайдера и приоритет.
 */
object PlaybackProviderID {
    const val ANILIBERTY = "AniLiberty"
    const val ANIMEGO = "AnimeGo"
    const val YUMMY = "YummyAnime"
    const val OTHER = "Other"

    fun priority(provider: String): Int = when (provider) {
        ANILIBERTY -> 0
        ANIMEGO -> 1
        YUMMY -> 2
        else -> 3
    }
}

/**
 * Ссылка на постер с приоритетом обложек AniLiberty.
 */
data class PosterReference(
    val url: String?,
    val aniLibertyUrl: String? = null,
    val title: String = "",
    val year: Int? = null,
    val shikimoriId: Int? = null
) {
    val cacheKeys: List<String>
        get() {
            val keys = mutableListOf<String>()
            shikimoriId?.let { keys.add("shiki:$it") }
            val name = title.lowercase().replace(Regex("[^a-z0-9]"), "")
            if (name.length >= 5) {
                year?.let { keys.add("title:$it:$name") }
            }
            return keys
        }
}

/* ============ DTO провайдеров ============ */

/* --- AniLiberty --- */

@Serializable
data class AniLibertyRelease(
    val id: Int,
    val shikimori: AniLibertyExternalId?,
    val name: AniLibertyName,
    val year: Int?,
    val poster: AniLibertyPoster?,
    val description: String?,
    val episodes: List<AniLibertyEpisode>?,
    val genres: List<AniLibertyGenre>?,
    val type: AniLibertyReleaseType?,
    val alias: String? = null,
    val season: AniLibertyReleaseType? = null,
    @SerialName("publish_day") val publishDay: PublishDay? = null,
    @SerialName("average_duration_of_episode") val duration: Int? = null,
    @SerialName("added_in_users_favorites") val favorites: Int? = null,
    @SerialName("is_ongoing") val isOngoing: Boolean? = null,
    @SerialName("episodes_total") val episodesTotal: Int? = null,
    @SerialName("created_at") val createdAt: String? = null,
    @SerialName("fresh_at") val freshAt: String? = null,
    @SerialName("is_blocked_by_geo") val isBlockedByGeo: Boolean? = null,
    @SerialName("is_blocked_by_copyrights") val isBlockedByCopyrights: Boolean? = null,
    @SerialName("latest_episode") val latestEpisode: AniLibertyLatestEpisode? = null
) {
    @Serializable
    data class PublishDay(val value: Int?, val description: String?)

    @Serializable
    data class AniLibertyExternalId(val id: Int?)

    @Serializable
    data class AniLibertyName(val main: String, val english: String?)

    @Serializable
    data class AniLibertyPoster(val src: String?)

    @Serializable
    data class AniLibertyGenre(val id: Int?, val name: String)

    @Serializable
    data class AniLibertyReleaseType(val value: String?, val description: String?)

    @Serializable
    data class AniLibertyLatestEpisode(@SerialName("ordinal") val ordinal: Double?)

    val genreNames: List<String> get() = genres?.map { it.name } ?: emptyList()

    val latestEpisodeNumber: Double?
        get() = latestEpisode?.ordinal ?: (episodes?.map { it.ordinal }?.maxOrNull())

    val posterUrl: String?
        get() = poster?.src?.let { if (it.startsWith("/")) "https://api.anilibria.app$it" else it }
}

@Serializable
data class AniLibertyEpisode(
    val id: String,
    @SerialName("ordinal") val ordinal: Double,
    @SerialName("hls_480") val hls480: String?,
    @SerialName("hls_720") val hls720: String?,
    @SerialName("hls_1080") val hls1080: String?,
    val opening: AniLibertySegment?,
    val ending: AniLibertySegment?
) {
    @Serializable
    data class AniLibertySegment(val start: Double?, val stop: Double?)
}

/* --- AnimeGo --- */

@Serializable
data class AnimeGoTitle(
    val path: String,
    val title: String,
    val english: String?,
    val year: Int?,
    val posterUrl: String?,
    val genres: List<String> = emptyList(),
    val announced: Boolean = false
) {
    val pageUrl: String?
        get() = "https://animego.me$path"
}

@Serializable
data class AnimeGoVoice(
    val name: String,
    val embedUrl: String,
    val source: String = "AnimeGo",
    val playerName: String = "AniBoom",
    val remoteEpisode: Int? = null,
    val remoteTranslation: Int? = null
)

/* --- YummyAnime --- */

@Serializable
data class YummyTitle(
    @SerialName("anime_id") val id: Int,
    @SerialName("anime_url") val alias: String = "",
    val title: String,
    @SerialName("original_title") val originalTitle: String?,
    @SerialName("other_titles") val otherTitles: List<String>?,
    val japanese: String?,
    val year: Int?,
    val description: String?,
    val poster: YummyPoster?,
    @SerialName("remote_ids") val remoteIds: YummyRemoteIds?,
    @SerialName("anime_status") val animeStatus: YummyStatus?,
    @SerialName("episodes") val airing: YummyAiring?,
    val genres: List<YummyGenre>? = null
) {
    @Serializable
    data class YummyGenre(val title: String)

    @Serializable
    data class YummyPoster(val medium: String?, val fullsize: String?)

    @Serializable
    data class YummyRemoteIds(@SerialName("shikimori_id") val shikimoriId: Int?)

    @Serializable
    data class YummyStatus(val alias: String?)

    @Serializable
    data class YummyAiring(val aired: Int?, @SerialName("next_date") val nextDate: Double?)

    val posterUrl: String?
        get() = (poster?.medium ?: poster?.fullsize)?.let { url ->
            val httpsUrl = if (url.startsWith("//")) "https:$url" else url
            httpsUrl.takeIf { it.startsWith("https://") }
        }

    val pageUrl: String?
        get() = if (alias.isNotEmpty() && alias.length <= 250 && Regex("^[A-Za-z0-9][A-Za-z0-9_-]*$").matches(alias)) {
            "https://old.yummyani.me/catalog/item/$alias"
        } else null
}

@Serializable
data class YummyVideo(
    @SerialName("video_id") val videoId: Int,
    val number: String?,
    @SerialName("iframe_url") val iframeUrl: String?,
    val data: YummyVideoInformation?,
    val skips: PlaybackSkipMarkers?
) {
    @Serializable
    data class YummyVideoInformation(
        val dubbing: String?,
        val player: String?,
        @SerialName("iframe_url") val iframeUrl: String?,
        @SerialName("hls_url") val hlsUrl: String?,
        @SerialName("video_url") val videoUrl: String?,
        val url: String?,
        @SerialName("player_url") val playerUrl: String?
    )

    val episode: Int?
        get() = number?.toIntOrNull()

    val name: String
        get() = listOfNotNull(data?.dubbing, data?.player).joinToString(" · ")
}

@Serializable
data class YummyListItem(
    @SerialName("anime_id") val id: Int,
    val title: String,
    val poster: YummyTitle.YummyPoster?,
    @SerialName("remote_ids") val remoteIds: YummyTitle.YummyRemoteIds?,
    val user: YummyUser?
) {
    @Serializable
    data class YummyUser(val list: YummyList?)

    @Serializable
    data class YummyList(val list: YummyCategoryList?, @SerialName("is_fav") val favorite: Boolean = false)

    @Serializable
    data class YummyCategoryList(val id: Int)
}

/* ============ Модели UI ============ */

@Serializable
data class TitleCardItem(
    val id: String,
    val title: String,
    val year: Int?,
    val posterUrl: String?,
    val source: String,
    val subtitle: String = "",
    val updated: String? = null,
    val progress: Float = 0f,
    val shikimoriId: Int? = null
)

@Serializable
data class HistoryItem(
    val id: String,
    val title: String,
    val episodeNumber: Double,
    val posterUrl: String?,
    val progress: Float
)
