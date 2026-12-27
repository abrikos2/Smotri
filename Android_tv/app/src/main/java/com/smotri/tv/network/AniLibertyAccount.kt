package com.smotri.tv.network

import com.smotri.tv.model.card
import com.smotri.tv.model.BookmarkCategory
import com.smotri.tv.model.TitleCardItem
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.UUID
import java.util.concurrent.TimeUnit

data class DeviceCode(val code: String, val deviceId: String, val expiresAt: Long)

@Serializable
private data class OtpResponse(val otp: Otp, @SerialName("remaining_time") val seconds: Double) {
    @Serializable
    data class Otp(val code: JsonPrimitive)
}

@Serializable
private data class SignInResponse(val token: String)

object AniLibertyAccount {
    private const val base = "https://api.anilibria.app/api/v1/accounts"
    private val http = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .callTimeout(15, TimeUnit.SECONDS).build()

    suspend fun start(): DeviceCode {
        val device = UUID.randomUUID().toString()
        val response = post<OtpResponse>("/otp/get", buildJsonObject { put("device_id", device) })
        val code = response.otp.code.content
        require(code.toIntOrNull() != null && response.seconds > 0)
        return DeviceCode(code, device, System.currentTimeMillis() + (response.seconds * 1000).toLong())
    }

    suspend fun finish(device: DeviceCode): String {
        check(device.expiresAt > System.currentTimeMillis())
        return post<SignInResponse>("/otp/login", buildJsonObject {
            put("device_id", device.deviceId)
            put("code", device.code.toInt())
        }).token.also { require(it.isNotBlank()) }
    }

    suspend fun login(name: String, password: String): String =
        post<SignInResponse>("/users/auth/login", buildJsonObject {
            put("login", name.trim())
            put("password", password)
        }).token.also { require(it.isNotBlank()) }

    internal fun favoriteRequest(token: String, id: Int, add: Boolean): Request {
        require(id > 0)
        val body = buildJsonArray { addJsonObject { put("release_id", id) } }
        return Request.Builder().url("$base/users/me/favorites")
            .header("Authorization", "Bearer $token").header("Accept", "application/json")
            .method(if (add) "POST" else "DELETE", body.toString().toRequestBody(jsonMime)).build()
    }

    suspend fun setFavorite(token: String, id: Int, add: Boolean) = withContext(Dispatchers.IO) {
        val ids = execute<List<Int>>(favoriteRequest(token, id, add))
        check((id in ids) == add)
    }

    suspend fun favorites(token: String) = releasePages(token, "favorites/releases")

    internal suspend fun collections(token: String): List<Pair<TitleCardItem, BookmarkCategory>> {
        val ids = withContext(Dispatchers.IO) {
            val request = Request.Builder().url("$base/users/me/collections/ids")
                .header("Authorization", "Bearer $token").header("Accept", "application/json").build()
            collectionIds(execute<JsonArray>(request))
        }
        return ids.values.distinct().flatMap { category ->
            val type = collectionTypes.entries.single { it.value == category }.key
            releasePages(token, "collections/releases?type_of_collection=$type")
                .filter { ids[it.id.toInt()] == category }.map { it to category }
        }
    }

    private suspend fun releasePages(token: String, path: String) = withContext(Dispatchers.IO) {
        val releases = linkedMapOf<String, TitleCardItem>()
        var page = 1
        while (true) {
            val separator = if ('?' in path) "&" else "?"
            val request = Request.Builder().url("$base/users/me/$path${separator}page=$page&limit=50")
                .header("Authorization", "Bearer $token").header("Accept", "application/json").build()
            val response = execute<JsonObject>(request)
            val rows = apiJson.decodeFromJsonElement<ReleasePage>(response).data
            val previousSize = releases.size
            rows.map { it.card() }.forEach { releases[it.id] = it }
            val pages = response["meta"]?.jsonObject?.get("pagination")?.jsonObject
                ?.get("total_pages")?.jsonPrimitive?.intOrNull
            if (if (pages != null) page >= pages else rows.size < 50) break
            check(releases.size > previousSize)
            page++
        }
        releases.values.toList()
    }

    internal fun history(token: String) = historyPages({ page, _ ->
        val request = Request.Builder().url("$base/users/me/views/history?page=$page&limit=50")
            .header("Authorization", "Bearer $token").header("Accept", "application/json").build()
        val response = execute<JsonObject>(request)
        val pages = response.getValue("meta").jsonObject.getValue("pagination").jsonObject
            .getValue("total_pages").jsonPrimitive.int
        response.getValue("data").jsonArray to (page < pages)
    }, ::libertyProgress)

    suspend fun uploadWatch(token: String, episodeID: String, time: Double, watched: Boolean) = withContext(Dispatchers.IO) {
        val request = Request.Builder()
            .url("$base/users/me/views/timecodes")
            .header("Authorization", "Bearer $token")
            .header("Accept", "application/json")
            .header("Content-Type", "application/json")
            .post(buildJsonArray { addJsonObject {
                put("release_episode_id", episodeID)
                put("time", time)
                put("is_watched", watched)
            } }.toString().toRequestBody("application/json".toMediaType()))
            .build()
        http.newCall(request).execute().use {
            if (!it.isSuccessful) throw ApiException(it.code)
        }
    }

    private suspend inline fun <reified T> post(path: String, body: JsonObject): T = withContext(Dispatchers.IO) {
        val request = Request.Builder().url(base + path).header("Accept", "application/json")
            .post(body.toString().toRequestBody("application/json".toMediaType())).build()
        execute<T>(request)
    }

    private inline fun <reified T> execute(request: Request): T = http.newCall(request).execute().use { response ->
        if (!response.isSuccessful) throw ApiException(response.code)
        apiJson.decodeFromString<T>(requireNotNull(response.body).string())
    }
}

internal val collectionTypes = mapOf(
    "PLANNED" to BookmarkCategory.PLANNED, "WATCHING" to BookmarkCategory.WATCHING,
    "WATCHED" to BookmarkCategory.WATCHED, "POSTPONED" to BookmarkCategory.PAUSED,
    "ABANDONED" to BookmarkCategory.DROPPED
)

internal fun collectionIds(rows: JsonArray): Map<Int, BookmarkCategory> = buildMap {
    for (row in rows) {
        val id = when (row) {
            is JsonArray -> row.firstOrNull()
            is JsonObject -> row["release_id"]
            else -> null
        }?.jsonPrimitive?.intOrNull ?: error("Missing collection release")
        val type = when (row) {
            is JsonArray -> row.getOrNull(1)
            is JsonObject -> row["type_of_collection"]
            else -> null
        }?.jsonPrimitive?.content
        collectionTypes[type]?.let { if (id > 0) put(id, it) }
    }
}
