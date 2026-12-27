package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.*
import java.time.Instant

internal fun libertyProgress(row: JsonObject): WatchProgress? {
    val episode = row["release_episode"] as? JsonObject ?: return null
    val title = episode["release"] as? JsonObject ?: return null
    val id = title["id"]?.jsonPrimitive?.intOrNull?.takeIf { it > 0 } ?: return null
    val name = (title["name"] as? JsonObject)?.get("main")?.jsonPrimitive?.contentOrNull ?: return null
    val poster = (title["poster"] as? JsonObject)?.get("src")?.jsonPrimitive?.contentOrNull
    val number = episode["ordinal"]?.jsonPrimitive?.doubleOrNull ?: return null
    val duration = episode["duration"]?.jsonPrimitive?.doubleOrNull ?: 0.0
    val time = row["time"]?.jsonPrimitive?.doubleOrNull?.takeIf { it >= 0 } ?: return null
    val date = runCatching { Instant.parse(row["updated_at"]?.jsonPrimitive?.content).toEpochMilli() }.getOrNull() ?: return null
    val key = "$id:${number.episodeLabel()}"
    val watched = row["is_watched"]?.jsonPrimitive?.booleanOrNull == true
    return WatchProgress(id, name, poster?.let { if (it.startsWith("/")) "https://api.anilibria.app$it" else it },
        key, number, if (watched && duration > 0) duration else time, duration, null,
        if (watched) json.encodeToString(listOf(key)) else "[]", date, PlaybackProviderID.ANILIBERTY,
        id.toString(), title["year"]?.jsonPrimitive?.intOrNull,
        (title["shikimori"] as? JsonObject)?.get("id")?.jsonPrimitive?.intOrNull)
}

// Publish each page independently. A later failure or repeated page must not lose earlier rows.
internal fun historyPages(load: suspend (page: Int, offset: Int) -> Pair<JsonArray, Boolean>,
                          parse: (JsonObject) -> WatchProgress?) = flow {
    val seen = hashSetOf<Pair<String, Double>>()
    val pages = hashSetOf<Int>()
    var offset = 0
    var page = 1
    while (true) {
        val (rows, more) = load(page, offset)
        if (rows.isEmpty() || !pages.add(rows.hashCode())) break
        val batch = rows.mapNotNull { (it as? JsonObject)?.let(parse) }
            .sortedByDescending { it.updatedAt }.filter { seen.add(it.libraryKey to it.episodeNumber) }
        if (batch.isNotEmpty()) emit(batch)
        if (!more) break
        offset += rows.size
        page++
    }
}.flowOn(Dispatchers.IO)
