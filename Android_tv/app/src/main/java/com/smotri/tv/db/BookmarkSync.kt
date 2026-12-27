package com.smotri.tv.db

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.*
import com.smotri.tv.model.*
import com.smotri.tv.model.PlaybackProviderID.ANILIBERTY
import com.smotri.tv.model.PlaybackProviderID.YUMMY
import com.smotri.tv.network.*
import com.smotri.tv.playback.TitleSession
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

@Serializable
internal data class CloudBookmark(val card: TitleCardItem, val category: BookmarkCategory)

internal fun YummyListItem.bookmark(): CloudBookmark? {
    val status = user?.list ?: return null
    val category = if (status.favorite) BookmarkCategory.FAVORITES else
        BookmarkCategory.entries.firstOrNull { it.listId != null && it.listId == status.list?.id } ?: return null
    val art = (poster?.medium ?: poster?.fullsize)?.let { if (it.startsWith("//")) "https:$it" else it }
    return CloudBookmark(TitleCardItem(id.toString(), title, null, art, YUMMY,
        shikimoriId = remoteIds?.shikimoriId), category)
}

// Favorite and viewing status are separate API resources. Never delete a status just to unstar a title.
@Serializable
internal data class BookmarkChange(val id: Int, val star: Boolean, val category: BookmarkCategory?)

internal fun bookmarkChanges(provider: String, id: Int, before: BookmarkCategory?, after: BookmarkCategory?) =
    buildList {
        if (provider !in listOf(ANILIBERTY, YUMMY) || id <= 0) return@buildList
        if (after == BookmarkCategory.FAVORITES || (before == BookmarkCategory.FAVORITES && after == null))
            add(BookmarkChange(id, true, after))
    }

@Serializable
internal data class BookmarkSnapshot(
    val rows: List<CloudBookmark> = emptyList(),
    val pending: List<BookmarkChange> = emptyList(),
    val confirmed: Set<String> = emptySet(),
    val provider: String = ""
) {
    fun refreshed(fresh: List<CloudBookmark>): BookmarkSnapshot {
        val known = fresh.filter { it.category == BookmarkCategory.FAVORITES }.flatMap { it.card.syncKeys }
        return copy(rows = fresh, pending = emptyList(), confirmed = confirmed + known)
    }

    fun enqueue(changes: List<BookmarkChange>): BookmarkSnapshot {
        if (changes.isEmpty()) return this
        val latest = (pending + changes).associateBy { it.id to it.star }.values.toList()
        return copy(rows = rows.filterNot { row -> row.category == BookmarkCategory.FAVORITES && changes.any { it.id.toString() == row.card.id } }, pending = latest)
    }
}

internal interface BookmarkService {
    suspend fun fetch(): List<CloudBookmark>
    suspend fun send(change: BookmarkChange)
}

internal class RemoteBookmarks(private val provider: String, private val token: String, private val key: String?) : BookmarkService {
    override suspend fun fetch() = when (provider) {
        ANILIBERTY -> AniLibertyAccount.favorites(token).map { CloudBookmark(it, BookmarkCategory.FAVORITES) } +
            AniLibertyAccount.collections(token).map { (card, category) -> CloudBookmark(card, category) }
        YUMMY -> YummyAccount.lists(requireNotNull(key), token).mapNotNull { it.bookmark() }
        else -> error("Unknown provider")
    }

    override suspend fun send(change: BookmarkChange) {
        when {
            !change.star -> Unit // TV never modifies a collection.
            provider == ANILIBERTY -> AniLibertyAccount.setFavorite(token, change.id, change.category != null)
            else -> YummyAccount.setFavorite(requireNotNull(key), token, change.id, change.category != null)
        }
    }
}

internal fun snapshotKey(provider: String) = stringPreferencesKey("bookmarks.v1.$provider")
private fun Preferences.snapshot(provider: String) =
    this[snapshotKey(provider)]?.let { apiJson.decodeFromString<BookmarkSnapshot>(it) } ?: BookmarkSnapshot(provider = provider)

internal class BookmarkSync(
    private val store: DataStore<Preferences>,
    private val accounts: Map<String, Preferences.Key<String>>,
    private val api: (String, Preferences) -> BookmarkService,
    private val scope: CoroutineScope
) {
    private val locks = accounts.mapValues { Mutex() }
    val status = MutableStateFlow<Map<String, String>>(emptyMap())
    private val snapshots = store.data.map { data ->
        accounts.mapNotNull { (provider, key) -> data[key]?.let { data.snapshot(provider) } }
    }.distinctUntilChanged()
    internal val imported = snapshots.map { states -> states.flatMap { it.rows }.map { Favorite(it.card, 0L, it.category) } }

    fun shelf(saved: Flow<List<Favorite>>) = combine(saved, snapshots) { local, remote ->
        visibleBookmarks(local, remote)
    }

    // Only explicit export may send items saved before a user connected this account.
    suspend fun export(provider: String, local: List<Favorite>) {
        val key = accounts.getValue(provider)
        store.edit { data ->
            if (data[key] == null) return@edit
            val state = data.snapshot(provider)
            val changes = local.filter { it.category == BookmarkCategory.FAVORITES && it.savedAt > 0 }
                .mapNotNull { item -> item.remoteId(provider) }.distinct()
                .filterNot { id -> state.rows.any { it.card.id == id.toString() && it.category == BookmarkCategory.FAVORITES } }
                .map { BookmarkChange(it, true, BookmarkCategory.FAVORITES) }
            data[snapshotKey(provider)] = apiJson.encodeToString(state.enqueue(changes))
        }
        refresh(provider).join()
    }

    suspend fun edit(title: TitleSession, before: BookmarkCategory?, after: BookmarkCategory?, saved: Favorite? = null) {
        val affected = mutableSetOf<String>()
        store.edit { data ->
            for ((provider, key) in accounts) {
                if (data[key] == null) continue
                val snapshot = data.snapshot(provider)
                val remote = snapshot.rows.firstOrNull { title.matches(it.card) }
                val id = title.identities.singleOrNull { it.provider == provider }?.providerId?.toIntOrNull()
                    ?: remote?.card?.id?.toIntOrNull() ?: saved?.remoteId(provider) ?: continue
                if (before == BookmarkCategory.FAVORITES && after == null &&
                    remote != null && remote.category != BookmarkCategory.FAVORITES) continue
                val changes = bookmarkChanges(provider, id, remote?.category ?: before, after)
                if (changes.isEmpty()) continue
                data[snapshotKey(provider)] = apiJson.encodeToString(snapshot.enqueue(changes))
                affected.add(provider)
            }
        }
        affected.forEach { refresh(it) }
    }

    fun refresh(provider: String) = scope.launch {
        val key = accounts.getValue(provider)
        locks.getValue(provider).withLock {
            val original = store.data.first()
            val session = original[key] ?: return@withLock
            val snapshot = original.snapshot(provider)
            fun report(value: String) = status.update { it + (provider to value) }
            report("Синхронизация…")
            try {
                val service = api(provider, original)
                var expected = snapshot
                for (change in snapshot.pending) {
                    val current = store.data.first()
                    if (current[key] != session || current.snapshot(provider) != expected) return@withLock
                    service.send(change)
                    store.edit { data ->
                        if (data[key] == session && data.snapshot(provider) == expected) {
                            expected = expected.copy(pending = expected.pending - change)
                            data[snapshotKey(provider)] = apiJson.encodeToString(expected)
                        }
                    }
                }
                var fresh = service.fetch()
                // AniLiberty may briefly return the old list after acknowledging a star edit.
                if (provider == ANILIBERTY && snapshot.pending.isNotEmpty()) {
                    for (waitMs in listOf(1000L, 2000L, 4000L)) {
                        val stars = fresh.filter { it.category == BookmarkCategory.FAVORITES }.map { it.card.id }.toSet()
                        if (snapshot.pending.all { (it.id.toString() in stars) == (it.category != null) }) break
                        delay(waitMs)
                        val current = store.data.first()
                        if (current[key] != session || current.snapshot(provider) != expected) return@withLock
                        fresh = service.fetch()
                    }
                }
                store.edit { current ->
                    // A newer edit or sign-in wins. Its own refresh will drain the updated queue.
                    if (current[key] == session && current.snapshot(provider) == expected) {
                        current[snapshotKey(provider)] = apiJson.encodeToString(expected.refreshed(fresh))
                        report("В избранном · ${fresh.distinctBy { it.card.libraryKey }.size}")
                    }
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                if (store.data.first()[key] == session)
                    report(if (e is ApiException && e.code in listOf(401, 403)) "Войдите снова" else "Ошибка. Повторить")
            }
        }
    }
}

private val TitleCardItem.syncKeys: List<String>
    get() = listOfNotNull(libraryKey, shikimoriId?.let { "shiki:$it" })

internal fun Favorite.remoteId(provider: String): Int? =
    (when (provider) {
        ANILIBERTY -> libertyId
        YUMMY -> yummyId
        else -> null
    } ?: card.id.takeIf { card.source == provider }?.toIntOrNull())?.takeIf { it > 0 }

internal fun visibleBookmarks(local: List<Favorite>, mirrors: List<BookmarkSnapshot>): List<Favorite> {
    val live = mirrors.flatMap { it.rows }.sortedBy { it.category != BookmarkCategory.FAVORITES }
    val managed = mirrors.flatMapTo(mutableSetOf()) { it.confirmed }
    val starred = live.filter { it.category == BookmarkCategory.FAVORITES }.flatMapTo(mutableSetOf()) { it.card.syncKeys }
    val pending = mirrors.flatMap { mirror ->
        mirror.pending.filter { it.star && it.category != null }.map { "${mirror.provider}:${it.id}" }
    }.toSet()
    val visible = local.filter { item ->
        val keys = item.card.syncKeys + listOfNotNull(item.libertyId?.let { "$ANILIBERTY:$it" }, item.yummyId?.let { "$YUMMY:$it" })
        item.category != BookmarkCategory.FAVORITES || keys.none(managed::contains) || keys.any(starred::contains) ||
            keys.any(pending::contains)
    }
    return visible + live.map { Favorite(it.card, 0L, it.category) }
}
