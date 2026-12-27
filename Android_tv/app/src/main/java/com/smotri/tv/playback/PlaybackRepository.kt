package com.smotri.tv.playback

import com.smotri.tv.model.*
import com.smotri.tv.network.*
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Репозиторий воспроизведения: объединение серий из разных источников,
 * разрешение опций воспроизведения, получение медиапотоков.
 */
class PlaybackRepository(
    private val aniLibertyClient: AniLibertyClient,
    private val animeGoClient: AnimeGoClient,
    private val yummyClient: YummyAnimeClient
) {

    /**
     * Получить объединённые серии для тайтла из выбранного источника с подгрузкой связанных.
     */
    suspend fun getEpisodes(source: CatalogPlaybackSource): List<CatalogEpisode> {
        return when (source) {
            is CatalogPlaybackSource.AniLiberty -> loadAniLiberty(source.release)
            is CatalogPlaybackSource.AnimeGo -> loadAnimeGo(source.title)
            is CatalogPlaybackSource.YummyAnime -> loadYummy(source.title)
        }
    }

    private suspend fun loadAniLiberty(release: AniLibertyRelease): List<CatalogEpisode> {
        return (release.episodes ?: emptyList()).map { ep ->
            val streams = ep.streams.map { (qualityStr, url) ->
                val quality = qualityStr.dropLast(1).toIntOrNull()
                PlaybackOption(
                    id = "aniliberty:${release.id}:${ep.id}:$qualityStr",
                    source = "AniLiberty",
                    label = qualityStr,
                    location = PlaybackLocation.Direct(url),
                    providerId = PlaybackProviderID.ANILIBERTY,
                    studio = "AniLiberty",
                    quality = quality,
                    playerName = "AniLiberty"
                )
            }
            CatalogEpisode(
                id = "aniliberty:${release.id}:${ep.id}",
                number = ep.ordinal,
                options = streams,
                opening = ep.opening?.let { PlaybackSkipMarkers(PlaybackSegment(it.start, it.stop), null) },
                ending = ep.ending?.let { PlaybackSkipMarkers(null, PlaybackSegment(it.start, it.stop)) },
                listedProviders = listOf("AniLiberty"),
                placeholder = ep.ordinal == 1.0 && streams.isEmpty()
            )
        }
    }

    private suspend fun loadAnimeGo(title: AnimeGoTitle): List<CatalogEpisode> {
        val id = animeGoId(title.path)
        return animeGoClient.getEpisodeNumbers(title.path, title.pageUrl).map { number ->
            CatalogEpisode("animego:$id:episode:$number", number.toDouble(), listedProviders = listOf("AnimeGo"))
        }
    }

    private suspend fun loadYummy(title: YummyTitle): List<CatalogEpisode> {
        val videos = yummyClient.videos(title.id)
        return videos.filter { it.episode != null }.groupBy { requireNotNull(it.episode) }.entries.sortedBy { it.key }.map { (number, entries) ->
            val options = entries.mapNotNull { video ->
                video.playbackOption(title.pageUrl, number, title.id)
            }
            CatalogEpisode(
                id = "yummy:episode:$number",
                number = number.toDouble(),
                options = options,
                listedProviders = listOf("YummyAnime")
            )
        }.filter { it.options.isNotEmpty() }
    }

    /**
     * Получить опции воспроизведения для серии (дополнительные голоса от связанных источников).
     */
    suspend fun getOptions(episode: CatalogEpisode, source: CatalogPlaybackSource): List<PlaybackOption> {
        if (source is CatalogPlaybackSource.AnimeGo) {
            if (episode.options.isNotEmpty()) return episode.options
            val number = episode.number.toInt()
            return animeGoClient.getVoices(source.title.path, number, source.title.pageUrl).mapNotNull { voice ->
                val location = providerLocation(voice.embedUrl, voice.playerName,
                    number, source.title.pageUrl) ?: return@mapNotNull null
                PlaybackOption(
                    id = "${episode.id}:${voice.playerName}:${voice.remoteTranslation ?: voice.name}",
                    source = "AnimeGo", label = "${voice.name} · ${voice.playerName}",
                    location = location, providerId = PlaybackProviderID.ANIMEGO,
                    studio = dubbingDisplayName(voice.name), playerName = normalizedPlayerName(voice.playerName),
                    remoteEpisode = voice.remoteEpisode, remoteTranslation = voice.remoteTranslation
                )
            }.distinctBy { it.id }
        }
        if (source is CatalogPlaybackSource.YummyAnime) {
            if (episode.options.isNotEmpty()) return episode.options
            val number = episode.number.toInt()
            return yummyClient.videos(source.title.id).mapNotNull { video ->
                if (video.episode != number) return@mapNotNull null
                video.playbackOption(source.title.pageUrl, number, source.title.id)
            }.distinctBy { it.id }
        }
        return episode.options
    }

    /**
     * Разрешить выбранный вариант воспроизведения в медиапоток.
     */
    suspend fun resolve(option: PlaybackOption): ResolvedNativeMedia {
        return when (val input = option.location) {
            is PlaybackLocation.Direct -> ResolvedNativeMedia(url = input.url, markers = option.skipMarkers)
            is PlaybackLocation.Cvh -> CvhPlaybackApi.resolve(input.url)
            is PlaybackLocation.AniBoom -> AniBoomPlayer.resolve(input)
            is PlaybackLocation.Kodik -> KodikPlayer.resolve(input)
        }
    }
}

/* ============ Источники воспроизведения ============ */

sealed class CatalogPlaybackSource {
    data class AniLiberty(val release: AniLibertyRelease) : CatalogPlaybackSource()
    data class AnimeGo(val title: AnimeGoTitle) : CatalogPlaybackSource()
    data class YummyAnime(val title: YummyTitle) : CatalogPlaybackSource()
}

/* ============ Расширения для YummyVideo ============ */

fun YummyVideo.playbackOption(pageUrl: String?, episode: Int, animeId: Int): PlaybackOption? {
    val studio = data?.dubbing ?: "Неизвестная озвучка"
    val player = data?.player ?: "YummyAnime"
    val location = providerLocation(iframeUrl ?: return null, player, episode, pageUrl)
        ?: return null
    return PlaybackOption(
        id = "yummy:$videoId", source = "YummyAnime", label = name.ifBlank { player },
        location = location, providerId = PlaybackProviderID.YUMMY,
        studio = dubbingDisplayName(studio), playerName = normalizedPlayerName(player), yummyAnimeId = animeId, yummyEpisode = episode,
        skipMarkers = skips
    )
}

internal fun providerLocation(
    raw: String, player: String, episode: Int, pageUrl: String?
): PlaybackLocation? {
    val url = raw.toHttpUrlOrNull() ?: return null
    if (!url.isHttps || url.port != 443 || url.username.isNotEmpty() || url.password.isNotEmpty()) return null
    if (url.isProviderMedia()) return PlaybackLocation.Direct(url.toString())
    if (url.host == "ru.yummyani.me" && url.encodedPath == "/iframeCVH.html") {
        if (episode <= 0 || url.queryParameterValues("episode").singleOrNull()?.toIntOrNull() != episode) return null
        val anime = url.queryParameterValues("anime_id").singleOrNull() ?: return null
        if (anime.isEmpty() || anime.any { it !in '0'..'9' }) return null
        if (url.queryParameter("dubbing_code").isNullOrBlank() && url.queryParameter("dubbing").isNullOrBlank()) return null
        return PlaybackLocation.Cvh(url.toString())
    }
    if (normalizedPlayerName(player) == "Kodik" && pageUrl != null && KodikPlayer.supports(url, episode, pageUrl)) {
        return PlaybackLocation.Kodik(url.toString(), pageUrl, episode)
    }
    if (normalizedPlayerName(player) == "AniBoom" && url.host in setOf("aniboom.one", "aniboom.tv")) {
        return PlaybackLocation.AniBoom(url.toString(), pageUrl)
    }
    // A provider page cannot be passed to ExoPlayer. Keep only the studio's supported media.
    return null
}

/* ============ Расширения для AniLibertyEpisode ============ */

val AniLibertyEpisode.streams: List<Pair<String, String>>
    get() = listOf(
        "1080p" to hls1080,
        "720p" to hls720,
        "480p" to hls480
    ).mapNotNull { (quality, raw) ->
        val url = raw?.toHttpUrlOrNull() ?: return@mapNotNull null
        if (!url.isHttps || url.username.isNotEmpty() || url.password.isNotEmpty()) return@mapNotNull null
        quality to url.toString()
    }
