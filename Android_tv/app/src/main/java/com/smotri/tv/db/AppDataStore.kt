package com.smotri.tv.db

import android.app.Application
import android.content.Context
import android.util.Log
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import androidx.room.Room
import coil.imageLoader
import com.smotri.tv.model.*
import com.smotri.tv.playback.TitleSession
import com.smotri.tv.network.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import java.io.IOException

private val Context.settings by preferencesDataStore("tv_settings")

internal data class PlaybackSettings(
    val speed: Float = 1f, val aspect: Int = 0,
    val autoNext: Boolean = true, val autoSkip: Boolean = false
)

object AppDataStore : PlaybackStore {
    const val YUMMY_PUBLIC_KEY = "367704eb-9327-4965-88d0-68938534c23d"

    internal fun effectiveYummyKey(custom: String?) = custom?.takeIf { it.isNotBlank() } ?: YUMMY_PUBLIC_KEY
    private lateinit var app: Application
    lateinit var library: LibraryDao
        private set
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val writes = Mutex()
    private val prioritiesKey = stringPreferencesKey("player_priorities")
    private val studiosKey = stringPreferencesKey("player_known_studios")
    private val next = booleanPreferencesKey("player_auto_next")
    private val skip = booleanPreferencesKey("player_auto_skip")
    private val speed = floatPreferencesKey("player_speed")
    private val resize = intPreferencesKey("player_resize")
    private val key = stringPreferencesKey("yummy_app_key")
    private val token = stringPreferencesKey("anilibria_token")
    private val yummySession = stringPreferencesKey("yummy_session")
    private val goSession = stringPreferencesKey("animego_session")
    private val json = Json { ignoreUnknownKeys = true; explicitNulls = false }
    private val prefs by lazy {
        app.settings.data.catch {
            if (it is IOException) emit(emptyPreferences()) else throw it
        }
    }

    internal val playbackSettings by lazy {
        prefs.map {
            PlaybackSettings(
                speed = it[speed]?.takeIf { value -> value in 0.25f..2f } ?: 1f,
                aspect = (it[resize] ?: 0).coerceIn(0, 2),
                autoNext = it[next] ?: true,
                autoSkip = it[skip] ?: false
            )
        }.distinctUntilChanged()
    }
    val autoNextEpisode by lazy { playbackSettings.map { it.autoNext }.distinctUntilChanged() }
    val autoSkipSegments by lazy { playbackSettings.map { it.autoSkip }.distinctUntilChanged() }
    val playbackSpeed by lazy { playbackSettings.map { it.speed }.distinctUntilChanged() }
    val aspect by lazy { playbackSettings.map { it.aspect }.distinctUntilChanged() }
    val visits by lazy { library.visits() }
    override val watchHistory by lazy { library.history() }
    internal val sync by lazy {
        BookmarkSync(app.settings, mapOf(PlaybackProviderID.ANILIBERTY to token, PlaybackProviderID.YUMMY to yummySession),
            { provider, data ->
                val field = if (provider == PlaybackProviderID.ANILIBERTY) token else yummySession
                RemoteBookmarks(provider, requireNotNull(AccountSecrets.open(requireNotNull(data[field]), field.name)),
                    effectiveYummyKey(data[key]?.let { AccountSecrets.open(it, key.name) }))
            }, scope)
    }
    val bookmarks by lazy { sync.shelf(library.favorites()) }
    val favorites by lazy { bookmarks.map { rows -> rows.map { it.card } } }
    val yummyAppKey by lazy { secret(key).map { effectiveYummyKey(it) }.distinctUntilChanged() }
    val anilibriaToken by lazy { secret(token) }
    val yummyToken by lazy { secret(yummySession) }
    val animeGoSession by lazy { secret(goSession) }

    fun initDataStore(context: Context) {
        if (::app.isInitialized) return
        app = context.applicationContext as Application
        library = Room.databaseBuilder(app, LibraryDatabase::class.java, "smotri.db")
            .addMigrations(migrateLibrary1To2, migrateLibrary2To3, migrateLibrary3To4).build().library()
    }

    private fun secret(name: Preferences.Key<String>) = prefs.map { it[name] }
        .distinctUntilChanged().map { it?.let { value -> AccountSecrets.open(value, name.name) } }
        .flowOn(Dispatchers.IO)

    // Queue before returning to the UI. An older periodic save must not overwrite
    // the seek or exit that follows it, even when the screen's scope is cancelled.
    private fun persist(change: suspend () -> Unit) {
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            writes.withLock {
                try {
                    withContext(Dispatchers.IO) { change() }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    Log.w("SmotriTV", "Could not save local changes (${e.javaClass.simpleName})")
                }
            }
        }
    }

    private fun write(change: (MutablePreferences) -> Unit) = persist { app.settings.edit { change(it) } }

    private suspend fun saveSecret(name: Preferences.Key<String>, value: String?) = withContext(Dispatchers.IO) {
        app.settings.edit {
            if (name == token) it.remove(snapshotKey(PlaybackProviderID.ANILIBERTY))
            if (name == yummySession || name == key &&
                effectiveYummyKey(it[key]?.let { old -> AccountSecrets.open(old, key.name) }) != effectiveYummyKey(value)) {
                it.remove(snapshotKey(PlaybackProviderID.YUMMY))
                it.remove(yummySession)
            }
            if (value.isNullOrBlank()) it.remove(name)
            else it[name] = AccountSecrets.seal(value, name.name)
        }
        Unit
    }

    suspend fun connectYummy(appKey: String, session: String) = withContext(Dispatchers.IO) {
        app.settings.edit {
            it[key] = AccountSecrets.seal(appKey, key.name)
            it[yummySession] = AccountSecrets.seal(session, yummySession.name)
            it.remove(snapshotKey(PlaybackProviderID.YUMMY))
        }
        Unit
    }

    suspend fun saveYummyAppKey(value: String?) = saveSecret(key, value)
    suspend fun saveAniLibertyToken(value: String?) = saveSecret(token, value)
    suspend fun saveYummyToken(value: String?) = saveSecret(yummySession, value)
    suspend fun saveAnimeGoSession(value: String?) = saveSecret(goSession, value)
    fun saveAutoNextEpisode(enabled: Boolean) = write { it[next] = enabled }
    fun saveAutoSkipSegments(enabled: Boolean) = write { it[skip] = enabled }
    fun savePlaybackSpeed(value: Float) = write { it[speed] = value }
    fun saveAspect(value: Int) = write { it[resize] = value.coerceIn(0, 2) }
    override fun saveWatchProgress(progress: WatchProgress) = persist { library.saveAndShow(progress) }

    private val progressWrites = Mutex()

    fun uploadProgress(option: PlaybackOption, options: List<PlaybackOption>, progress: WatchProgress) {
        val destination = option.historyTarget(options) ?: return
        scope.launch(start = CoroutineStart.UNDISPATCHED) {
            progressWrites.withLock {
                try {
                    val time = progress.position.toInt()
                    val duration = progress.duration.toInt()
                    when (destination) {
                        is HistoryTarget.Liberty -> anilibriaToken.first()?.let {
                            AniLibertyAccount.uploadWatch(it, destination.uuid, progress.position, progress.completed)
                        }
                        is HistoryTarget.Yummy -> {
                            val key = yummyAppKey.first()
                            val token = yummyToken.first() ?: return@withLock
                            YummyAccount.uploadWatch(key, token, destination.video, time, duration,
                                (progress.updatedAt / 1000).toInt())
                        }
                        is HistoryTarget.Go -> animeGoSession.first()?.let {
                            AnimeGoAccount.uploadWatch(it, destination.anime, option.remoteEpisode,
                                option.remoteTranslation, time, duration)
                        }
                    }
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { Log.w("SmotriTV", "История сохранена на устройстве") }
            }
        }
    }

    suspend fun importHistory(remote: List<WatchProgress>) = writes.withLock {
        val existing = watchHistory.first().groupBy { it.libraryKey }
        val updates = remote.mapNotNull { item ->
            val title = existing[item.libraryKey].orEmpty()
            val old = title.firstOrNull { it.episodeNumber == item.episodeNumber }
            if (old == null) item.copy(hidden = title.firstOrNull()?.hidden == true)
            else if (item.updatedAt > old.updatedAt) old.copy(
                position = item.position, duration = item.duration, updatedAt = item.updatedAt,
                completedEpisodeIds = if (item.completed) Json.encodeToString(listOf(old.episodeId)) else "[]",
                titleYear = old.titleYear ?: item.titleYear, shikimoriId = old.shikimoriId ?: item.shikimoriId,
                poster = old.poster?.takeUnless { it.contains("/episode/") } ?: item.poster)
            else if (item.poster != null && (old.poster == null || old.poster.contains("/episode/")))
                old.copy(poster = item.poster)
            else null
        }
        if (updates.isNotEmpty()) library.savePage(updates)
    }

    fun recordVisit(session: TitleSession) = persist {
        val existing = visits.first().filter { session.matches(it.card) }
        val hidden = existing.firstOrNull()?.hidden ?: (session.records(watchHistory.first()).firstOrNull()?.hidden == true)
        val details = session.liberty?.card()
        val card = if (details == null) session.card else session.card.copy(
            subtitle = details.subtitle, updated = details.updated)
        library.recordVisit(existing, TitleVisit(card, hidden = hidden))
    }

    fun updateHistory(session: TitleSession, hidden: Boolean?) = persist {
        val matching = visits.first().filter { session.matches(it.card) }
        library.updateHistory(session.records(watchHistory.first()), hidden, matching)
    }

    fun editBookmark(session: TitleSession, category: BookmarkCategory?) = persist {
        val current = bookmarks.first().filter { session.matches(it.card) }
        fun linked(provider: String) = session.identities.singleOrNull { it.provider == provider }
            ?.providerId?.toIntOrNull() ?: current.firstNotNullOfOrNull { it.remoteId(provider) }
        val mapping = Favorite(session.card, libertyId = linked(PlaybackProviderID.ANILIBERTY),
            yummyId = linked(PlaybackProviderID.YUMMY))
        val item = category?.let { mapping.copy(category = it) }
        library.updateBookmark(current.map { it.card }, item)
        sync.edit(session, current.firstOrNull()?.category, category, mapping)
    }

    @OptIn(coil.annotation.ExperimentalCoilApi::class)
    suspend fun clearCache() = withContext(Dispatchers.IO) {
        library.clearCache()
        app.imageLoader.memoryCache?.clear()
        app.imageLoader.diskCache?.clear()
    }

    override val priorities by lazy {
        prefs.map { settings ->
            settings[prioritiesKey]?.let { runCatching { json.decodeFromString<PlaybackPriorities>(it) }.getOrNull() }
                ?: PlaybackPriorities()
        }.distinctUntilChanged()
    }

    val knownStudios by lazy {
        prefs.map { row -> row[studiosKey]?.split('\n').orEmpty().filter(String::isNotBlank) }.distinctUntilChanged()
    }

    fun savePriorities(value: PlaybackPriorities) = write { it[prioritiesKey] = json.encodeToString(value) }

    override fun rememberStudios(options: List<PlaybackOption>) = write { row ->
        val existing = row[studiosKey]?.split('\n').orEmpty()
        val studios = options.asSequence().map { dubbingDisplayName(it.studio) }
            .filter { it.length <= 80 && dubbingIdentity(it) != null }.toList()
        row[studiosKey] = (existing + studios).distinctBy(::dubbingIdentity).takeLast(250).joinToString("\n")
    }

    private fun preferenceKey(key: String) = stringPreferencesKey("player_voice_$key")

    override fun rememberVoice(key: String, pref: VoicePreference) = write {
        it[preferenceKey(key)] = json.encodeToString(pref)
    }

    override suspend fun loadVoice(key: String, legacyKey: String): VoicePreference? {
        val settings = prefs.first()
        val value = settings[preferenceKey(key)] ?: settings[preferenceKey(legacyKey)] ?: return null
        return runCatching { json.decodeFromString<VoicePreference>(value) }.getOrNull()
    }
}

fun WatchProgress.toHistoryItem() = HistoryItem(
    id = releaseId.toString(), title = title, episodeNumber = episodeNumber,
    posterUrl = poster, progress = if (duration > 0) (position / duration * 100).toFloat() else 0f
)
