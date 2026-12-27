package com.smotri.tv.playback

import com.smotri.tv.model.*
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Only an exact, unambiguous series reference may supply additional studios. */
internal object CvhVoices {
    private const val EMBED = "https://ru.yummyani.me/iframeCVH.html"

    private fun PlaybackOption.reference(number: Double): HttpUrl? {
        val url = (location as? PlaybackLocation.Cvh)?.url?.toHttpUrlOrNull() ?: return null
        if (!url.isHttps || url.host != "ru.yummyani.me" || url.encodedPath != "/iframeCVH.html" ||
            url.port != 443 || url.username.isNotEmpty() || url.password.isNotEmpty()) return null
        val id = url.queryParameterValues("anime_id").singleOrNull() ?: return null
        if (id.isEmpty() || id.any { it !in '0'..'9' }) return null
        return url.takeIf { it.queryParameterValues("episode").singleOrNull()?.toIntOrNull()?.toDouble() == number }
    }

    fun reference(episode: CatalogEpisode, siblings: List<CatalogEpisode>): HttpUrl? {
        val n = episode.number.toInt()
        if (n <= 0 || episode.number != n.toDouble()) return null
        val direct = episode.options.mapNotNull { it.reference(episode.number) }.distinctBy { it.queryParameter("anime_id") }
        if (direct.isNotEmpty()) return direct.singleOrNull()
        val id = siblings.asSequence().flatMap { sibling ->
            sibling.options.mapNotNull { it.reference(sibling.number)?.queryParameter("anime_id") }
        }.distinct().take(2).singleOrNull() ?: return null
        return EMBED.toHttpUrl().newBuilder()
            .addQueryParameter("anime_id", id).addQueryParameter("episode", n.toString()).build()
    }

    fun studios(
        playlist: CvhPlaybackApi.Playlist,
        reference: HttpUrl,
        episode: CatalogEpisode
    ): List<PlaybackOption> {
        val n = episode.number.toInt()
        if (playlist.isRegionDenied || n <= 0 || episode.number != n.toDouble() ||
            reference.queryParameter("episode")?.toIntOrNull() != n) return emptyList()
        val seen = episode.options.mapNotNull { existing ->
            val url = existing.reference(episode.number) ?: return@mapNotNull null
            CvhPlaybackApi.findVideoId(playlist, url.queryParameter("dubbing_code").orEmpty(), n,
                url.queryParameter("dubbing").orEmpty())
        }.toMutableSet()
        return playlist.items.mapNotNull { row ->
            if (row.episode != n && !(playlist.isSerial == false && n == 1 && row.episode == null)) return@mapNotNull null
            val studio = row.voiceStudio?.trim()?.takeIf { dubbingIdentity(it) != null } ?: return@mapNotNull null
            val id = CvhPlaybackApi.findVideoId(playlist, studio, n) ?: return@mapNotNull null
            if (!seen.add(id)) return@mapNotNull null
            val url = reference.newBuilder().removeAllQueryParameters("dubbing")
                .setQueryParameter("dubbing_code", studio).build()
            PlaybackOption(id = "cvh:$n:$id", source = PlaybackProviderID.YUMMY,
                label = "$studio · CVH", location = PlaybackLocation.Cvh(url.toString()),
                providerId = PlaybackProviderID.YUMMY, studio = dubbingDisplayName(studio), playerName = "CVH",
                yummyAnimeId = url.queryParameter("anime_id")?.toIntOrNull(), yummyEpisode = n)
        }
    }
}
