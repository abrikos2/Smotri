package com.smotri.tv.playback

import com.smotri.tv.model.*
import com.smotri.tv.network.*
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.time.TimeSource

fun mergeCatalogEpisodes(primary: List<CatalogEpisode>, additional: List<CatalogEpisode>): List<CatalogEpisode> {
    val result = sortedMapOf<Double, CatalogEpisode>()
    for (episode in primary + additional) {
        if (episode.number.isFinite() && episode.number > 0) {
            result[episode.number] = result[episode.number]?.mergedWith(episode) ?: episode
        }
    }
    return result.values.toList()
}

val CatalogPlaybackSource.suggestion: Suggestion
    get() = when (this) {
        is CatalogPlaybackSource.AniLiberty -> release.suggestion()
        is CatalogPlaybackSource.AnimeGo -> title.suggestion()
        is CatalogPlaybackSource.YummyAnime -> title.suggestion()
    }

private fun CatalogTitleMetadata.goTitle() = AnimeGoTitle(providerId, title, originalTitle, year, posterUrl)

private fun CatalogTitleMetadata.yummyTitle() = YummyTitle(providerId.toInt(), alias.orEmpty(), title, originalTitle,
    alternateTitles, null, year, description, posterUrl?.let { YummyTitle.YummyPoster(it, null) },
    shikimoriId?.let { YummyTitle.YummyRemoteIds(it) }, null, null)

fun YummyTitle.enriched(detail: YummyTitle): YummyTitle {
    require(id == detail.id && (year == null || detail.year == null || year == detail.year))
    val external = remoteIds?.shikimoriId
    require(external == null || detail.remoteIds?.shikimoriId == null || external == detail.remoteIds.shikimoriId)
    return copy(
        title = title.ifBlank { detail.title }, alias = alias.ifBlank { detail.alias },
        originalTitle = detail.originalTitle ?: originalTitle, japanese = detail.japanese ?: japanese,
        otherTitles = (listOfNotNull(detail.title, detail.originalTitle, originalTitle) +
            detail.otherTitles.orEmpty() + otherTitles.orEmpty()).filter { it.isNotBlank() }.distinctBy(::matchKey),
        year = detail.year ?: year, poster = poster ?: detail.poster, description = description ?: detail.description,
        remoteIds = detail.remoteIds?.takeIf { it.shikimoriId != null } ?: remoteIds,
        animeStatus = detail.animeStatus ?: animeStatus, airing = detail.airing ?: airing, genres = detail.genres ?: genres
    )
}

data class SourceEpisodes(val source: CatalogPlaybackSource, val episodes: List<CatalogEpisode>)

data class TitleSession(
    val selected: CatalogPlaybackSource, val synopsis: String?, val sources: List<SourceEpisodes> = emptyList(),
    val complete: Boolean = false, val failures: List<String> = emptyList()
) {
    val metadata = selected.suggestion.metadata
    val liberty = (sources.firstNotNullOfOrNull { it.source as? CatalogPlaybackSource.AniLiberty }
        ?: selected as? CatalogPlaybackSource.AniLiberty)?.release
    val identities = (listOf(metadata) + sources.map { it.source.suggestion.metadata }).distinctBy { it.key }
    val shikimoriId = identities.firstNotNullOfOrNull { it.shikimoriId }
    val episodes = sources.sortedBy { it.source.suggestion.metadata.provider != metadata.provider }
        .fold(emptyList<CatalogEpisode>()) { current, value -> mergeCatalogEpisodes(current, value.episodes) }
    val available = episodes.filter { !it.placeholder && (it.options.isNotEmpty() || PlaybackProviderID.ANIMEGO in it.listedProviders) }
    val card = selected.suggestion.card.copy(posterUrl = liberty?.posterUrl ?: metadata.posterUrl, shikimoriId = shikimoriId)
    val genres = selected.suggestion.genres.ifEmpty { sources.flatMap { it.source.suggestion.genres }.distinct() }
    fun includes(source: String, id: String?) = identities.any { it.provider == source && it.providerId == id }
    val preferenceId get() = shikimoriId?.let { "shiki:$it" } ?: metadata.stableKey
}

val AniLibertyRelease.denial: String? get() = when {
    isBlockedByCopyrights == true -> "Просмотр недоступен по ограничению правообладателя"
    isBlockedByGeo == true -> "Релиз недоступен в текущем регионе"
    else -> null
}

/** One in-memory session for details, playback and retry. Never serialize media URLs in routes or storage. */
interface PlayerCatalog {
    suspend fun open(provider: String, id: String, refresh: Boolean = false, publish: (TitleSession) -> Unit = {}): TitleSession
    suspend fun options(session: TitleSession, number: Double, refresh: Boolean = false): List<PlaybackOption>
    suspend fun additionalOptions(session: TitleSession, number: Double, refresh: Boolean = false): List<PlaybackOption> = emptyList()
    suspend fun resolve(option: PlaybackOption): ResolvedNativeMedia
}

class UnifiedCatalog(internal val catalog: CatalogRepository) : PlayerCatalog {
    private val repo = PlaybackRepository(catalog.liberty, catalog.go, catalog.yummy)
    private data class Entry<T>(val value: T, val created: TimeSource.Monotonic.ValueTimeMark = TimeSource.Monotonic.markNow()) {
        val fresh get() = created.elapsedNow().inWholeSeconds < 90
    }

    private val sessions = linkedMapOf<String, Entry<TitleSession>>()
    private val voices = linkedMapOf<String, Entry<List<PlaybackOption>>>()
    private val extras = linkedMapOf<String, Entry<List<PlaybackOption>>>()
    // A detail screen and player can ask for the same title while it is still loading.
    private val titleLocks = Array(16) { Mutex() }
    private val optionLocks = Array(16) { Mutex() }
    private val extraLocks = Array(16) { Mutex() }
    @Volatile private var revision = 0

    @Synchronized fun invalidate() {
        revision++
        sessions.clear()
        voices.clear()
        extras.clear()
    }

    @Synchronized private fun cached(key: String) = sessions[key]?.takeIf { it.fresh }?.value
    @Synchronized private fun cache(key: String, session: TitleSession, rev: Int) {
        if (revision != rev || session.available.isEmpty() || session.failures.isNotEmpty()) return
        sessions[key] = Entry(session)
        if (sessions.size > 12) sessions.remove(sessions.keys.first())
    }

    private suspend fun select(provider: String, id: String): TitleSession {
        val hint = catalog.hint(provider, id)
        val selected = when (provider) {
            PlaybackProviderID.ANILIBERTY -> CatalogPlaybackSource.AniLiberty(catalog.liberty.getRelease(id.toInt()))
            PlaybackProviderID.ANIMEGO -> {
                val summary = hint?.goTitle() ?: catalog.go.detail(id).first
                val exact = if (summary.year != null) summary else attempt {
                    catalog.go.searchTitles(summary.title).singleOrNull { animeGoId(it.path) == animeGoId(id) }
                } ?: summary
                CatalogPlaybackSource.AnimeGo(exact)
            }
            PlaybackProviderID.YUMMY -> {
                val summary = hint?.yummyTitle()
                val value = if (summary == null) catalog.yummy.detail(id.toInt())
                    else attempt { summary.enriched(catalog.yummy.detail(id.toInt())) } ?: summary
                CatalogPlaybackSource.YummyAnime(value)
            }
            else -> error("Неизвестный каталог")
        }
        val metadata = selected.suggestion.metadata
        catalog.remember(metadata)
        return TitleSession(selected, metadata.description)
    }

    override suspend fun open(
        provider: String, id: String, refresh: Boolean, publish: (TitleSession) -> Unit
    ): TitleSession = withContext(Dispatchers.IO) {
        val key = "$provider:$id"
        titleLocks[key.hashCode() and 15].withLock {
            if (!refresh) cached(key)?.let { return@withLock it }
            else synchronized(this@UnifiedCatalog) {
                sessions.remove(key)
                voices.keys.removeAll { it.startsWith("$key:") }
            }
            val rev = revision
            val initial = select(provider, id)
            if (initial.liberty?.denial != null) return@withLock initial.copy(complete = true)
            publish(initial)
            val result = discoverSources(initial, publish)
            ensureActive()
            check(rev == revision)
            cache(key, result, rev)
            result
        }
    }

    private suspend fun discoverSources(initial: TitleSession, publish: (TitleSession) -> Unit): TitleSession =
        coroutineScope {
            val meta = initial.metadata
            val lock = Any()
            val found = mutableListOf<SourceEpisodes>()
            val errors = mutableSetOf<String>()
            var summary = initial.synopsis

            fun snapshot(complete: Boolean) = initial.copy(synopsis = summary, complete = complete,
                sources = found.sortedBy { PlaybackProviderID.priority(it.source.suggestion.metadata.provider) },
                failures = errors.toList())

            val providers = listOf(PlaybackProviderID.ANILIBERTY, PlaybackProviderID.ANIMEGO, PlaybackProviderID.YUMMY)
            val workers = providers.map { provider ->
                launch {
                    val failures = mutableSetOf<String>()
                    val result = try {
                        withTimeoutOrNull(if (provider == meta.provider) 22_000L else 12_000L) {
                            val source = when {
                                provider == meta.provider -> initial.selected
                                provider == PlaybackProviderID.ANILIBERTY ->
                                    findLiberty(meta, failures)?.let { CatalogPlaybackSource.AniLiberty(it) }
                                provider == PlaybackProviderID.ANIMEGO ->
                                    findGo(meta, failures)?.let { CatalogPlaybackSource.AnimeGo(it) }
                                else -> findYummy(meta, failures)?.let { CatalogPlaybackSource.YummyAnime(it) }
                            }
                            if (source == null || source is CatalogPlaybackSource.AniLiberty && source.release.denial != null)
                                return@withTimeoutOrNull emptyList<SourceEpisodes>()
                            listOf(SourceEpisodes(source, repo.getEpisodes(source)))
                        } ?: run { failures.add(provider); emptyList() }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        failures += provider
                        emptyList()
                    }
                    ensureActive()
                    synchronized(lock) {
                        errors.addAll(failures)
                        found.addAll(result)
                        if (result.isNotEmpty()) publish(snapshot(false))
                    }
                }
            }
            val synopsis = launch {
                if (initial.selected is CatalogPlaybackSource.AnimeGo) {
                    val description = withTimeoutOrNull(4_000) {
                        attempt { catalog.go.detail(initial.selected.title.path).second }
                    }
                    if (description != null) synchronized(lock) {
                        summary = description
                        publish(snapshot(false))
                    }
                }
            }
            workers.joinAll()
            synopsis.join()
            snapshot(true)
        }

    private suspend fun findLiberty(meta: CatalogTitleMetadata, failures: MutableSet<String>): AniLibertyRelease? {
        val provider = PlaybackProviderID.ANILIBERTY
        val hint = catalog.matchingHint(provider, meta)
        val hits = linkedMapOf<Int, AniLibertyRelease>()
        fun match(item: AniLibertyRelease) = meta.confirmsIdentity(item.suggestion().metadata)
        suspend fun byId(id: Int) = catalog.liberty.getRelease(id).takeIf(::match)
        return try {
            if (hint != null) return byId(hint.providerId.toInt())
            val names = catalogLookupNames(meta.names)
            for (name in (listOf(meta.title) + names + listOfNotNull(meta.alias)).distinct()) {
                currentCoroutineContext().ensureActive()
                val values = try { catalog.liberty.searchReleases(name) }
                    catch (e: Exception) {
                        if (e is CancellationException || e.isDenial()) throw e
                        failures += provider
                        emptyList()
                    }
                values.filter(::match).forEach { hits[it.id] = it }
                if (hits.isNotEmpty() && name == meta.title) break
            }
            if (hits.isEmpty() && !meta.alias.isNullOrBlank()) {
                return attempt { catalog.liberty.releaseByAlias(meta.alias).takeIf(::match) }
            }
            hits.values.singleOrNull()?.let { byId(it.id) }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { failures += provider; null }
    }

    private suspend fun findGo(meta: CatalogTitleMetadata, failures: MutableSet<String>): AnimeGoTitle? {
        val provider = PlaybackProviderID.ANIMEGO
        catalog.matchingHint(provider, meta)?.let { return it.goTitle() }
        return discover(meta, provider, failures, catalog.go::searchTitles) { it.suggestion().metadata }
    }

    private suspend fun findYummy(meta: CatalogTitleMetadata, failures: MutableSet<String>): YummyTitle? {
        if (catalog.yummy.appKey.value == null) return null
        val provider = PlaybackProviderID.YUMMY
        catalog.matchingHint(provider, meta)?.let { return it.yummyTitle() }
        if (meta.shikimoriId != null) {
            try {
                catalog.yummy.titlesByShikimori(meta.shikimoriId).singleOrNull {
                    meta.confirmsIdentity(it.suggestion().metadata)
                }?.let { return it }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { failures += provider; if (e.isDenial()) return null }
        }
        return discover(meta, provider, failures, catalog.yummy::search) { it.suggestion().metadata }
    }

    private suspend fun <T> discover(
        meta: CatalogTitleMetadata, provider: String, failures: MutableSet<String>,
        search: suspend (String) -> List<T>, metadata: (T) -> CatalogTitleMetadata
    ): T? {
        val candidates = linkedMapOf<String, T>()
        for (name in catalogLookupNames(meta.names)) {
            currentCoroutineContext().ensureActive()
            try {
                search(name).forEach { value ->
                    val info = metadata(value)
                    if (meta.confirmsIdentity(info)) candidates.putIfAbsent(info.key, value)
                }
            } catch (e: CancellationException) { throw e }
            catch (e: Exception) { failures += provider; if (e.isDenial()) return null }
        }
        return candidates.values.singleOrNull()
    }

    override suspend fun options(session: TitleSession, number: Double, refresh: Boolean): List<PlaybackOption> =
        withContext(Dispatchers.IO) {
            val episode = session.available.firstOrNull { it.number == number } ?: return@withContext emptyList()
            val key = "${session.metadata.key}:$number:${session.identities.map { it.key }}"
            val rev = revision
            optionLocks[key.hashCode() and 15].withLock {
                if (!refresh) synchronized(this@UnifiedCatalog) {
                    voices[key]?.takeIf { it.fresh }?.let { return@withLock it.value }
                }
                val all = episode.options.toMutableList()
                // Ask AnimeGo for the original episode row, even if another provider already has video.
                val go = session.sources.firstOrNull { it.source is CatalogPlaybackSource.AnimeGo }
                val original = go?.episodes?.firstOrNull { it.number == number }
                var failed = false
                if (original != null) {
                    val options = attempt { repo.getOptions(original, go.source) }
                    if (options != null) all.addAll(options) else failed = true
                }
                // YummyAnime options are already present on the merged episode.
                val ordered = orderedPlaybackOptions(all)
                if (session.complete && session.failures.isEmpty() && !failed && ordered.isNotEmpty()) synchronized(this@UnifiedCatalog) {
                    if (rev != revision) return@synchronized
                    voices[key] = Entry(ordered)
                    if (voices.size > 80) voices.remove(voices.keys.first())
                }
                ordered
            }
        }

    override suspend fun additionalOptions(session: TitleSession, number: Double, refresh: Boolean): List<PlaybackOption> =
        withContext(Dispatchers.IO) {
            val episode = session.available.firstOrNull { it.number == number } ?: return@withContext emptyList()
            val reference = CvhVoices.reference(episode, session.episodes) ?: return@withContext emptyList()
            val animeId = reference.queryParameter("anime_id") ?: return@withContext emptyList()
            val key = "$animeId:$number:${episode.options.map { it.id }}"
            val rev = revision
            extraLocks[key.hashCode() and 15].withLock {
                if (!refresh) synchronized(this@UnifiedCatalog) {
                    extras[key]?.takeIf { it.fresh }?.let { return@withLock it.value }
                }
                val additional = withTimeoutOrNull(6_000) {
                    attempt {
                        val playlist = CvhPlaybackApi.loadPlaylist(animeId, number.toInt(), reference.toString())
                        CvhVoices.studios(playlist, reference, episode)
                    }
                } ?: return@withLock emptyList()
                synchronized(this@UnifiedCatalog) {
                    if (rev != revision) return@withLock emptyList()
                    extras[key] = Entry(additional)
                    if (extras.size > 80) extras.remove(extras.keys.first())
                }
                additional
            }
        }

    override suspend fun resolve(option: PlaybackOption) = withContext(Dispatchers.IO) { repo.resolve(option) }
}
