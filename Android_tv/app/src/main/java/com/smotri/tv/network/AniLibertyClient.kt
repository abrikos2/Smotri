package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.TimeUnit

internal val apiJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
}

@Serializable
internal data class ReleasePage(val data: List<AniLibertyRelease>)

@Serializable
internal data class ScheduleItem(
    val release: AniLibertyRelease,
    @SerialName("published_release_episode")
    val episode: AniLibertyRelease.AniLibertyLatestEpisode? = null
) {
    fun withEpisode() = release.copy(latestEpisode = episode ?: release.latestEpisode)
}

@Serializable
internal data class Schedule(val today: List<ScheduleItem>)

@Serializable
private data class Franchise(@SerialName("franchise_releases") val entries: List<Entry>) {
    @Serializable
    data class Entry(val release: AniLibertyRelease?)
}

data class CatalogFilter(
    val year: Int? = null,
    val season: String? = null,
    val genre: Int? = null,
    val popular: Boolean = true,
    val completed: Boolean = false
) {
    fun parameters() = buildMap {
        put("f[sorting]", if (popular) "RATING_DESC" else "FRESH_AT_DESC")
        year?.let {
            put("f[years][from_year]", it.toString())
            put("f[years][to_year]", it.toString())
        }
        season?.let { put("f[seasons]", it) }
        genre?.let { put("f[genres]", it.toString()) }
        if (completed) put("f[release_statuses]", "IS_NOT_ONGOING")
    }
}

class AniLibertyClient(
    private val client: OkHttpClient,
    private val baseUrl: String = "https://api.anilibria.app/api/v1"
) {
    suspend fun searchReleases(query: String): List<AniLibertyRelease> {
        val variants = releaseSearchQueries(query)
        val original = variants.firstOrNull() ?: return emptyList()
        val results = linkedMapOf<Int, AniLibertyRelease>()
        var received = false
        suspend fun append(request: suspend () -> List<AniLibertyRelease>) {
            try {
                request().forEach { results.putIfAbsent(it.id, it) }
                received = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e.isDenial()) throw e
                if (!received && e is IOException && e !is ApiException) throw e
            }
        }
        for (variant in variants) {
            append { get("/app/search/releases", mapOf("query" to variant)) }
            if (results.values.any { titleSearchScore(original, listOfNotNull(it.name.main, it.name.english, it.alias)) == 10000 })
                return results.values.toList()
        }
        append { get<ReleasePage>("/anime/catalog/releases",
            mapOf("f[search]" to variants.last(), "limit" to "30")).data }
        if (!received) throw IOException("Не удалось выполнить поиск")
        return results.values.toList()
    }

    suspend fun releaseByAlias(alias: String): AniLibertyRelease {
        require(alias.length in 8..200 && alias.matches(Regex("[A-Za-z0-9][A-Za-z0-9_-]+")) && alias.any { it.isLetter() })
        return get("/anime/releases/$alias")
    }

    suspend fun getRelease(id: Int): AniLibertyRelease =
        get<AniLibertyRelease>("/anime/releases/$id").also { require(it.id == id) }

    suspend fun getLatestReleases(limit: Int = 30): List<AniLibertyRelease> =
        get("/anime/releases/latest", mapOf("limit" to limit.toString()))

    internal suspend fun releasesByIds(ids: List<Int>): List<AniLibertyRelease> {
        require(ids.size in 1..20 && ids.all { it > 0 })
        return get<ReleasePage>("/anime/releases/list", mapOf("ids" to ids.joinToString(","), "limit" to "20"))
            .data.filter { it.id in ids }
    }

    internal suspend fun popular(genreIds: List<Int>, page: Int): List<AniLibertyRelease> {
        val filter = CatalogFilter().parameters().toMutableMap()
        if (genreIds.isNotEmpty()) filter["f[genres]"] = genreIds.distinct().sorted().joinToString(",")
        return get<ReleasePage>("/anime/catalog/releases",
            filter + mapOf("page" to page.toString(), "limit" to "30")).data
    }

    suspend fun related(id: Int): List<AniLibertyRelease> =
        get<List<Franchise>>("/anime/franchises/release/$id")
            .flatMap { it.entries }.mapNotNull { it.release }.filter { it.id != id }.distinctBy { it.id }

    suspend fun today() = get<Schedule>("/anime/schedule/now").today.map { it.withEpisode() }

    suspend fun week() = get<List<ScheduleItem>>("/anime/schedule/week").map { it.withEpisode() }

    suspend fun genres(): List<AniLibertyRelease.AniLibertyGenre> =
        get("/anime/catalog/references/genres")

    suspend fun getCatalog(
        page: Int = 1,
        limit: Int = 30,
        filter: CatalogFilter = CatalogFilter()
    ): List<AniLibertyRelease> = get<ReleasePage>(
        "/anime/catalog/releases",
        filter.parameters() + mapOf("page" to page.toString(), "limit" to limit.toString())
    ).data

    private suspend inline fun <reified T> get(
        path: String,
        params: Map<String, String> = emptyMap()
    ): T = withContext(Dispatchers.IO) {
        val url = (baseUrl + path).toHttpUrl().newBuilder()
        params.forEach { (key, value) -> url.addQueryParameter(key, value) }
        val request = Request.Builder().url(url.build()).header("Accept", "application/json").build()
        apiJson.decodeFromString<T>(client.readCatalog(request))
    }
}

internal fun Throwable.isDenial() = this is ApiException && code in setOf(401, 403, 429, 451)

class ApiException(val code: Int, val errorMessage: String? = null) : IOException(errorMessage ?: "HTTP $code")

fun createAniLibertyClient() = AniLibertyClient(
    OkHttpClient.Builder().callTimeout(20, TimeUnit.SECONDS).build()
)
