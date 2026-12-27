package com.smotri.tv.network

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.jsoup.Jsoup
import java.util.concurrent.TimeUnit

internal val accountHttp = OkHttpClient.Builder()
    .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false)
    .callTimeout(15, TimeUnit.SECONDS).build()

internal val jsonMime = "application/json".toMediaType()
internal val json = Json { ignoreUnknownKeys = true; explicitNulls = false }

object YummyAccount {
    suspend fun login(key: String, login: String, password: String): String {
        val auth = request(key, null, "/profile/login", "POST", buildJsonObject {
            put("login", login.trim())
            put("password", password)
            put("need_json", true)
        }).jsonObject
        val success = auth["success"]?.jsonPrimitive?.booleanOrNull == true
        if (!success) {
            val msg = auth["message"]?.jsonPrimitive?.contentOrNull
                ?: auth["error"]?.jsonPrimitive?.contentOrNull
                ?: "Неверный логин или пароль"
            throw ApiException(401, msg)
        }
        return requireNotNull(auth["token"]?.jsonPrimitive?.contentOrNull?.takeIf { it.isNotBlank() }) {
            "Токен не получен от сервера"
        }
    }

    internal fun history(key: String, token: String) = historyPages({ _, offset ->
        val rows = request(key, token, "/video/watch-history?limit=100&offset=$offset").jsonArray
        rows to (rows.size >= 100)
    }, ::progress)

    private fun progress(obj: JsonObject): com.smotri.tv.model.WatchProgress? {
        val animeId = obj["anime_id"]?.jsonPrimitive?.intOrNull ?: 0
        val title = obj["title"]?.jsonPrimitive?.contentOrNull ?: ""
        val poster = when (val image = obj["poster"]) {
            is JsonObject -> (image["medium"] ?: image["fullsize"])?.jsonPrimitive?.contentOrNull
            is JsonPrimitive -> image.contentOrNull
            else -> null
        }
        val epTitle = obj["ep_title"]?.jsonPrimitive?.contentOrNull ?: ""
        val date = obj["date"]?.jsonPrimitive?.doubleOrNull ?: 0.0
        val endTime = obj["end_time"]?.jsonPrimitive?.doubleOrNull ?: 0.0
        val duration = obj["duration"]?.jsonPrimitive?.doubleOrNull ?: 0.0
        val episodeNumber = epTitle.toIntOrNull()?.toDouble() ?: 0.0
        if (animeId <= 0 || episodeNumber <= 0 || duration <= 0 || endTime < 0) return null
        val episodeId = "yummy:episode:${episodeNumber.toInt()}"
        val image = poster?.let { if (it.startsWith("//")) "https:$it" else it }
        return com.smotri.tv.model.WatchProgress(
            releaseId = animeId,
            title = title,
            poster = image,
            episodeId = episodeId,
            episodeNumber = episodeNumber,
            position = if (endTime < duration) endTime else duration,
            duration = duration,
            completedEpisodeIds = if (endTime >= duration * 0.9) json.encodeToString(listOf(episodeId)) else "[]",
            updatedAt = (date * 1000).toLong(),
            source = com.smotri.tv.model.PlaybackProviderID.YUMMY,
            sourceId = animeId.toString(),
            voice = null,
            titleYear = (obj["year"] as? JsonPrimitive)?.intOrNull,
            shikimoriId = ((obj["remote_ids"] as? JsonObject)?.get("shikimori_id") as? JsonPrimitive)?.intOrNull,
            genreNames = null
        )
    }

    suspend fun uploadWatch(key: String, token: String, video: Int, time: Int, duration: Int, date: Int) {
        val body = buildJsonObject { put("time", time); put("duration", duration); put("date", date) }
        check(request(key, token, "/video/$video", "PUT", body).jsonPrimitive.boolean)
    }

    suspend fun lists(key: String, token: String): List<com.smotri.tv.model.YummyListItem> {
        val id = request(key, token, "/profile").jsonObject.getValue("id").jsonPrimitive.int
        require(id > 0)
        return apiJson.decodeFromJsonElement(request(key, token, "/users/$id/lists"))
    }

    suspend fun setFavorite(key: String, token: String, anime: Int, add: Boolean) {
        require(anime > 0)
        val result = if (add) request(key, token, "/anime/$anime/list/fav", "PUT",
            buildJsonObject { put("date", System.currentTimeMillis() / 1000) })
        else request(key, token, "/anime/$anime/list/fav", "DELETE")
        check(result.jsonPrimitive.boolean)
    }

    internal suspend fun request(
        key: String, token: String?, path: String, method: String = "GET", data: JsonElement? = null
    ) = withContext(Dispatchers.IO) {
        require(path.startsWith('/') && key.isNotBlank())
        val request = Request.Builder().url("https://api.yani.tv$path")
            .header("X-Application", key).header("Accept", "application/json")
            .apply { token?.let { header("Authorization", "Bearer $it") } }
            .method(method, data?.toString()?.toRequestBody(jsonMime)).build()
        accountHttp.newCall(request).execute().use { response ->
            if (!response.isSuccessful) throw ApiException(response.code)
            apiJson.parseToJsonElement(requireNotNull(response.body).string()).jsonObject.getValue("response")
        }
    }
}

object AnimeGoAccount {
    private val loginUrl = "$ANIMEGO_BASE_URL/login".toHttpUrl()

    internal fun withSession(request: Request, session: String?): Request {
        val url = request.url
        require(url.isHttps && url.host == loginUrl.host && url.port == 443)
        val cookie = session?.let { Cookie.parse(loginUrl, it) } ?: return request
        if (!valid(cookie) || !cookie.matches(url)) return request
        return request.newBuilder().header("Cookie", "REMEMBERME=${cookie.value}").build()
    }

    private fun valid(cookie: Cookie) = cookie.name == "REMEMBERME" && cookie.domain == loginUrl.host &&
        cookie.path == "/" && cookie.persistent && cookie.expiresAt > System.currentTimeMillis() &&
        cookie.value.isNotBlank() && cookie.value != "deleted"

    internal fun form(html: String, username: String, password: String): FormBody {
        val candidates = Jsoup.parse(html, loginUrl.toString()).select("form[method=post]").filter { form ->
            loginUrl.resolve(form.attr("action")) == loginUrl &&
                form.selectFirst("input[name=_username]") != null &&
                form.selectFirst("input[name=_password][type=password]") != null &&
                form.select("input[name=_csrf_token][type=hidden]").size == 1
        }
        val form = candidates.single()
        val csrf = form.select("input[name=_csrf_token]").single().attr("value")
        require(csrf.length in 1..4096)
        return FormBody.Builder().add("_csrf_token", csrf).add("_username", username.trim())
            .add("_password", password).apply {
                if (form.selectFirst("input[name=_remember_me]") != null) add("_remember_me", "on")
            }.build()
    }

    suspend fun login(username: String, password: String): String = withContext(Dispatchers.IO) {
        // Only this login attempt shares form cookies. Never forward the password on a redirect.
        val get = Request.Builder().url(loginUrl).header("Accept", "text/html, application/xhtml+xml").build()
        val submit = accountHttp.newCall(get).execute().use { result ->
            if (!result.isSuccessful) throw ApiException(result.code)
            val cookies = Cookie.parseAll(loginUrl, result.headers).filter { it.matches(loginUrl) }
            val body = form(requireNotNull(result.body).string(), username, password)
            get.newBuilder().post(body).header("Origin", ANIMEGO_BASE_URL).header("Referer", loginUrl.toString())
                .apply { if (cookies.isNotEmpty()) header("Cookie", cookies.joinToString("; ") { "${it.name}=${it.value}" }) }
                .build()
        }
        accountHttp.newCall(submit).execute().use { result ->
            if (!result.isSuccessful) {
                val redirect = result.header("Location")?.let(loginUrl::resolve)
                if (result.code !in listOf(302, 303) || redirect?.isHttps != true ||
                    redirect.host != loginUrl.host || redirect.port != 443) throw ApiException(result.code)
            }
            Cookie.parseAll(loginUrl, result.headers).single(::valid).toString()
        }
    }

    suspend fun watchHistory(session: String): List<com.smotri.tv.model.WatchProgress> = withContext(Dispatchers.IO) {
        val get = withSession(Request.Builder().url("$ANIMEGO_BASE_URL/")
            .header("Accept", "text/html, application/xhtml+xml").build(), session)
        accountHttp.newCall(get).execute().use { result ->
            if (!result.isSuccessful) throw ApiException(result.code)
            val html = requireNotNull(result.body).string()
            if (!html.contains("href=\"/profile/\"")) throw ApiException(401)
            parseContinueWatching(html)
        }
    }

    suspend fun uploadWatch(session: String, anime: Int, episode: Int?, translation: Int?, time: Int, duration: Int) = withContext(Dispatchers.IO) {
        val body = buildJsonObject {
            put("animeId", anime)
            put("episodeId", episode)
            put("translationId", translation)
            put("currentTime", time)
            put("duration", duration)
        }
        val url = "$ANIMEGO_BASE_URL/video/progress".toHttpUrl()
        val request = Request.Builder().url(url)
            .header("Origin", ANIMEGO_BASE_URL)
            .header("Referer", loginUrl.toString())
            .header("Content-Type", "application/json")
            .post(body.toString().toRequestBody(jsonMime))
            .build()
        accountHttp.newCall(withSession(request, session)).execute().use { result ->
            if (!result.isSuccessful) throw ApiException(result.code)
            val response = result.body?.string().orEmpty()
            if (response.isNotBlank() && (response.trimStart().startsWith("<") ||
                    apiJson.parseToJsonElement(response).jsonObject["success"]?.jsonPrimitive?.booleanOrNull == false)) throw ApiException(401)
        }
    }

    internal fun parseContinueWatching(html: String): List<com.smotri.tv.model.WatchProgress> {
        fun clock(value: String): Int? {
            val parts = value.split(":")
            if (parts.size !in 2..3 || !parts.all { it.length in 1..3 && it.toIntOrNull() != null }) return null
            if (!parts.drop(1).all { (it.toIntOrNull() ?: 60) < 60 && it.length == 2 }) return null
            return parts.fold(0) { acc, p -> acc * 60 + (p.toIntOrNull() ?: 0) }
        }
        val doc = Jsoup.parse(html, loginUrl.toString())
        val results = mutableListOf<com.smotri.tv.model.WatchProgress>()
        doc.select("div[data-continue-watching-target=\"slide\"]").forEach { slide ->
            val card = slide.outerHtml().take(12000)
            fun capture(pattern: String): String? {
                val regex = java.util.regex.Pattern.compile(pattern)
                val match = regex.matcher(card)
                return if (match.find() && match.groupCount() >= 1) match.group(1)?.trim() else null
            }
            val path = capture("""href=\"(/anime/[a-zA-Z0-9_-]+-\d+)#player""")
            val id = path?.split("-")?.lastOrNull()?.toIntOrNull() ?: return@forEach
            if (id <= 0) return@forEach
            val name = capture("""cw__title">\s*([^<]+)""") ?: "Anime"
            val episodeStr = capture("""cw__episode[^>]*>[^<\d]*(\d+)""")
            val episode = episodeStr?.toIntOrNull() ?: return@forEach
            val raw = capture("""cw__time[^>]*>([^<]+)""") ?: return@forEach
            val times = raw.split("/").mapNotNull { clock(it.trim()) }
            if (times.size != 2 || times[1] <= 0) return@forEach
            val key = episode.toString()
            val poster = slide.select("img[src]").map { it.absUrl("src") }
                .firstOrNull { it.startsWith("https://img.animego.me/anime/") }
            val pos = if (times[0] < times[1]) times[0].toDouble() else times[1].toDouble()
            results.add(com.smotri.tv.model.WatchProgress(
                releaseId = id,
                title = name.replace("&amp;", "&").replace("&quot;", "\""),
                poster = poster,
                episodeId = key,
                episodeNumber = episode.toDouble(),
                position = pos.toDouble(),
                duration = times[1].toDouble(),
                completedEpisodeIds = if (pos >= 0.9 * times[1]) json.encodeToString(listOf(key)) else "[]",
                updatedAt = 0L,
                source = com.smotri.tv.model.PlaybackProviderID.ANIMEGO,
                sourceId = path,
                voice = null,
                titleYear = null,
                shikimoriId = null,
                genreNames = null
            ))
        }
        return results
    }
}
