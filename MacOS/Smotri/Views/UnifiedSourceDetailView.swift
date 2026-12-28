import SwiftUI
import AppKit
import AVKit
import Observation
import Combine

@MainActor
protocol PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode]
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption]
    func episodes(for source: CatalogPlaybackSource, publish: ([CatalogEpisode]) -> Void) async throws -> [CatalogEpisode]
    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource,
                 publish: ([PlaybackOption]) -> Void) async throws -> [PlaybackOption]
    func cachedOptions(for episode: CatalogEpisode, source: CatalogPlaybackSource) -> [PlaybackOption]?
    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation
    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia
    var discoveryDiagnostics: [String] { get }
    func invalidateCache()
}

extension PlaybackProviding {
    func episodes(for source: CatalogPlaybackSource, publish: ([CatalogEpisode]) -> Void) async throws -> [CatalogEpisode] {
        try await episodes(for: source)
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource,
                 publish: ([PlaybackOption]) -> Void) async throws -> [PlaybackOption] {
        try await options(for: episode, source: source)
    }

    func cachedOptions(for episode: CatalogEpisode, source: CatalogPlaybackSource) -> [PlaybackOption]? { nil }

    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia {
        guard case .direct(let url) = try await resolve(option) else { throw URLError(.unsupportedURL) }
        return ResolvedNativeMedia(url: url, markers: option.skipMarkers)
    }

    var discoveryDiagnostics: [String] { [] }
    func invalidateCache() {}
}

/// In-memory, bounded metadata cache. No resolved stream URLs or credentials
/// are persisted. Expired entries are removed rather than used on failures.
struct PlaybackMetadataCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let expires: Date
    }
    private var entries: [Key: Entry] = [:]
    let capacity: Int

    init(capacity: Int) { self.capacity = max(1, capacity) }

    mutating func value(for key: Key, now: Date = Date()) -> Value? {
        guard let entry = entries[key] else { return nil }
        guard entry.expires > now else {
            entries[key] = nil
            return nil
        }
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key, ttl: TimeInterval, now: Date = Date()) {
        entries = entries.filter { $0.value.expires > now }
        entries[key] = Entry(value: value, expires: now.addingTimeInterval(ttl))
        if entries.count > capacity {
            let overflow = entries.count - capacity
            for key in entries.sorted(by: { $0.value.expires < $1.value.expires }).prefix(overflow).map(\.key) {
                entries[key] = nil
            }
        }
    }

    mutating func remove(where predicate: (Key) -> Bool) {
        entries = entries.filter { !predicate($0.key) }
    }
}

/// Resolves provider matches once per title. A failed secondary provider does not
/// prevent the primary catalogue from being displayed.
@MainActor
final class CatalogPlaybackProvider: PlaybackProviding {
    private let hintedAnimeGo: AnimeGoTitle?
    private let hintedYummy: YummyTitle?
    private let hintedLiberty: Release?
    var linkedAnimeGo: AnimeGoTitle? {
        for item in sources {
            if case .animeGo(let go) = item.source { return go }
        }
        return hintedAnimeGo
    }
    var linkedRelease: Release? {
        for item in sources {
            if case .aniLiberty(let release) = item.source { return release }
        }
        return hintedLiberty
    }
    var linkedYummy: YummyTitle? {
        for item in sources {
            if case .yummy(let title) = item.source { return title }
        }
        return hintedYummy
    }
    var recommendationGenres: [String]? {
        for value in sources {
            if case .aniLiberty(let release) = value.source, !release.genreNames.isEmpty { return release.genreNames }
        }
        return sources.lazy.map { $0.source.suggestion.genres }.first { !$0.isEmpty }
    }
    private var sources: [(source: CatalogPlaybackSource, episodes: [CatalogEpisode])] = []
    private let loadEpisodes: @MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode]
    private let searchAnimeGo: @MainActor (String) async throws -> [AnimeGoTitle]
    private(set) var discoveryDiagnostics: [String] = []
    private var allowLibertySearch = true
    private struct CacheKey: Hashable {
        let provider: String
        let id: String
        let animeGoHint: String?
        let yummyHint: Int?
        let libertyHint: Int?
        let accountRevision: Int
        let animeGoAccountRevision: Int
        let cacheRevision: Int
    }
    private struct EpisodeKey: Hashable {
        let title: CacheKey
        let sourceID: String
        let number: Double
    }
    private struct Snapshot {
        let episodes: [CatalogEpisode]
        let sources: [(source: CatalogPlaybackSource, episodes: [CatalogEpisode])]
        let diagnostics: [String]
    }
    private static var titles = PlaybackMetadataCache<CacheKey, Snapshot>(capacity: 24)
    private static var animeGoVoices = PlaybackMetadataCache<EpisodeKey, [PlaybackOption]>(capacity: 96)
    private static var cvhVoices = PlaybackMetadataCache<EpisodeKey, [PlaybackOption]>(capacity: 96)
    private static var cacheRevision = 0

    static func clearCache() {
        cacheRevision += 1
        titles.remove { _ in true }
        animeGoVoices.remove { _ in true }
        cvhVoices.remove { _ in true }
    }

    private static func removeVoiceCache(for key: CacheKey) {
        animeGoVoices.remove { $0.title == key }
        cvhVoices.remove { $0.title == key }
    }
    private var activeKey: CacheKey?
    private var hadDiscoveryFailure = false
    private var hadExplicitDenial = false
    private let useSharedCache: Bool

    private func cacheKey(_ source: CatalogPlaybackSource) -> CacheKey {
        CacheKey(provider: source.metadata.provider.rawValue, id: source.metadata.providerID,
                 animeGoHint: hintedAnimeGo?.path, yummyHint: hintedYummy?.id,
                 libertyHint: hintedLiberty?.id, accountRevision: YummyAnime.shared.revision,
                 animeGoAccountRevision: AnimeGoAccount.shared.revision, cacheRevision: Self.cacheRevision)
    }

    func invalidateCache() {
        guard let key = activeKey else { return }
        Self.titles.remove { $0 == key }
        Self.removeVoiceCache(for: key)
        sources = []
        activeKey = nil
    }

    init(animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil,
         loadEpisodes: (@MainActor (CatalogPlaybackSource) async throws -> [CatalogEpisode])? = nil,
         searchAnimeGo: (@MainActor (String) async throws -> [AnimeGoTitle])? = nil) {
        hintedAnimeGo = animeGo
        hintedYummy = yummy
        hintedLiberty = liberty
        useSharedCache = loadEpisodes == nil && searchAnimeGo == nil
        self.loadEpisodes = loadEpisodes ?? { try await CatalogPlaybackAPI.episodes(for: $0) }
        self.searchAnimeGo = searchAnimeGo ?? { try await AnimeGoSearch.search($0) }
    }

    private func recordFailure(_ stage: String, _ error: Error) {
        hadDiscoveryFailure = true
        if CatalogNetwork.isExplicitDenial(error) {
            hadExplicitDenial = true
            if let key = activeKey {
                Self.titles.remove { $0 == key }
                Self.removeVoiceCache(for: key)
            }
        }
        let code = error as NSError
        let path = code.userInfo["AniLibertyPath"] as? String
        let type = code.userInfo["AniLibertyResponseType"] as? String
        let detail = path.map { " · " + $0 } ?? ""
        let response = type.map { " · " + $0 } ?? ""
        let explanation: String
        switch (code.domain, code.code) {
        case ("AniLiberty.RegionUnavailable", _):
            explanation = " · Релиз недоступен в текущем регионе (по данным сервиса)."
        case ("AniLiberty.CopyrightUnavailable", _):
            explanation = " · Сервис сообщает об ограничении правообладателя."
        case ("AniLiberty.HTTP", 404):
            explanation = " · Сервис не вернул данные релиза."
        case ("AniLiberty.UnexpectedHTML", _):
            explanation = " · Вместо JSON получена HTML-страница."
        default:
            explanation = ""
        }
        discoveryDiagnostics.append("\(stage): \(code.domain) (\(code.code))" + detail + response + explanation)
        if stage.lowercased().contains("animego"), let hint = CatalogNetwork.animeGoNetworkHint(error),
           !discoveryDiagnostics.contains(hint) {
            discoveryDiagnostics.append(hint)
        }
    }

    private func discoverAnimeGo(names: [String], matching: (AnimeGoTitle) -> Bool) async throws -> AnimeGoTitle? {
        let candidates = try await discoverCatalogCandidates(names: names, search: searchAnimeGo) {
            recordFailure("AnimeGo / поиск", $0)
        }
        let matches = candidates.filter(matching)
        let exactNames = candidates.filter { sharedCatalogName(names, $0.searchNames) }
        let unknownYear = exactNames.filter { $0.year == nil }.count
        discoveryDiagnostics.append("AnimeGo: результатов \(candidates.count), подтверждённых соответствий \(matches.count)")
        discoveryDiagnostics.append("AnimeGo: запросов \(catalogLookupNames(names).count), точных названий \(exactNames.count), без года среди точных \(unknownYear)")
        if matches.isEmpty {
            let best = candidates.map { candidate in
                (candidate, names.map { titleSearchScore(query: $0, names: candidate.searchNames) }.max() ?? 0)
            }.sorted { $0.1 > $1.1 }.prefix(3)
            let labels = best.map { "\($0.0.title.prefix(100)) [\($0.0.year.map(String.init) ?? "год неизвестен")]" }
            if !labels.isEmpty {
                discoveryDiagnostics.append("AnimeGo: ближайшие результаты (не объединены): " + labels.joined(separator: " | "))
            }
        }
        if !exactNames.isEmpty && matches.isEmpty {
            let years = Set(exactNames.compactMap(\.year)).sorted().map(String.init).joined(separator: ", ")
            discoveryDiagnostics.append("AnimeGo: годы точных результатов: " + (years.isEmpty ? "не указаны" : years))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func discoverYummy(names: [String], matching: (YummyTitle) -> Bool) async throws -> YummyTitle? {
        guard YummyAnime.shared.hasKey else {
            discoveryDiagnostics.append("YummyAnime: поиск недоступен без ключа приложения")
            return nil
        }
        let candidates = try await discoverCatalogCandidates(names: names, search: { try await YummyAnime.shared.search($0) }) {
            recordFailure("YummyAnime / поиск", $0)
        }
        let matches = candidates.filter(matching)
        discoveryDiagnostics.append("YummyAnime: результатов \(candidates.count), подтверждённых соответствий \(matches.count)")
        return matches.count == 1 ? matches.first : nil
    }

    private func libertySearch(_ query: String) async throws -> [Release] {
        do { return try await AniAPI.searchReleases(query) }
        catch {
            try Task.checkCancellation()
            if CatalogNetwork.isExplicitDenial(error) { allowLibertySearch = false }
            recordFailure("AniLiberty / поиск", error)
            return []
        }
    }

    func episodes(for source: CatalogPlaybackSource) async throws -> [CatalogEpisode] {
        try await episodes(for: source, publish: { _ in })
    }

    func episodes(for requestedSource: CatalogPlaybackSource,
                  publish: ([CatalogEpisode]) -> Void) async throws -> [CatalogEpisode] {
        let key = cacheKey(requestedSource)
        if case .aniLiberty(let release) = requestedSource, let error = release.availabilityError {
            activeKey = key
            invalidateCache()
            throw error
        }
        activeKey = key
        hadDiscoveryFailure = false
        hadExplicitDenial = false
        if useSharedCache, let cached = Self.titles.value(for: key) {
            sources = cached.sources
            discoveryDiagnostics = cached.diagnostics
            return cached.episodes
        }
        sources = []
        discoveryDiagnostics = []
        allowLibertySearch = true
        var source = requestedSource
        if case .yummy(let title) = requestedSource {
            // The search result is a summary; fetch the detail before cross-catalogue
            // matching. Failure must not prevent use of the original catalogue.
            do {
                let detail = try await YummyAnime.shared.detail(for: title)
                try Task.checkCancellation()
                source = .yummy(detail)
                discoveryDiagnostics.append("YummyAnime: полная карточка получена; вариантов названия \(catalogLookupNames(detail.catalogTitleNames).count), год \(detail.year.map(String.init) ?? "не указан")")
            } catch {
                try Task.checkCancellation()
                recordFailure("YummyAnime / полная карточка", error)
            }
        }
        var primaryError: Error?
        var merged: [CatalogEpisode] = []
        func load(_ candidate: CatalogPlaybackSource) async throws {
            try Task.checkCancellation()
            do {
                let episodes = try await loadEpisodes(candidate)
                try Task.checkCancellation()
                sources.append((candidate, episodes))
                let primary = sources.first { $0.source.metadata.provider == requestedSource.metadata.provider }?.episodes ?? []
                let combined = sources.reduce(primary) { result, entry in
                    entry.source.metadata.provider == requestedSource.metadata.provider
                        ? result : mergeCatalogEpisodes(primary: result, additional: entry.episodes)
                }
                if case .aniLiberty = candidate, !episodes.contains(where: { !$0.options.isEmpty }) {
                    discoveryDiagnostics.append("AniLiberty: нет прямых вариантов в эпизодах")
                }
                // An AnimeGo episode can add voices even when its episode row
                // has no options or the same number already exists.
                if !combined.isEmpty && !episodes.isEmpty { publish(combined) }
                merged = combined
            } catch {
                try Task.checkCancellation()
                let label: String
                switch candidate {
                case .aniLiberty(let release): label = "AniLiberty #\(release.id)"
                case .animeGo: label = "AnimeGo"
                case .yummy: label = "YummyAnime"
                }
                if candidate.metadata.provider == requestedSource.metadata.provider { primaryError = error }
                recordFailure(label + " / серии", error)
            }
        }

        var liberty: Release?
        switch source {
        case .aniLiberty(let release):
            liberty = release
        case .animeGo(let title):
            if let hintedLiberty, matches(hintedLiberty, title) { liberty = hintedLiberty }
            else {
                var candidates = try await libertySearch(title.title)
                if allowLibertySearch, let english = title.english, !candidates.contains(where: { matches($0, title) }) {
                    try Task.checkCancellation()
                    candidates += try await libertySearch(english)
                }
                var seen = Set<Int>()
                let distinct = candidates.filter { seen.insert($0.id).inserted }
                liberty = uniqueMatch(distinct, where: { matches($0, title) })
            }
        case .yummy(let title):
            if let hintedLiberty, matchesYummy(hintedLiberty, title) { liberty = hintedLiberty }
            else {
                var candidates = try await libertySearch(title.title)
                if candidates.filter({ matchesYummy($0, title) }).isEmpty {
                    try Task.checkCancellation()
                    for name in catalogLookupNames(title.catalogTitleNames).dropFirst() {
                        if !allowLibertySearch { break }
                        candidates += try await libertySearch(name)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowLibertySearch {
                        candidates += try await libertySearch(title.alias)
                    }
                    if !candidates.contains(where: { matchesYummy($0, title) }), allowLibertySearch {
                        do {
                            let detail = try await AniAPI.releaseByAlias(title.alias)
                            if matchesYummy(detail, title) { candidates.append(detail) }
                        } catch {
                            try Task.checkCancellation()
                            if CatalogNetwork.isExplicitDenial(error) { allowLibertySearch = false }
                            recordFailure("AniLiberty / поиск по alias", error)
                        }
                    }
                }
                var seen = Set<Int>()
                let distinct = candidates.filter { seen.insert($0.id).inserted }
                liberty = uniqueMatch(distinct, where: { matchesYummy($0, title) })
            }
        }
        try Task.checkCancellation()
        if liberty == nil { discoveryDiagnostics.append("AniLiberty: точное соответствие релиза не найдено") }
        if let liberty { try await load(.aniLiberty(liberty)) }

        // Match against the selected title to keep seasons separate.
        switch source {
        case .aniLiberty(let release):
            let animeGo: AnimeGoTitle?
            if let hintedAnimeGo, matches(release, hintedAnimeGo) { animeGo = hintedAnimeGo }
            else {
                animeGo = try await discoverAnimeGo(names: [release.name.main, release.name.english].compactMap { $0 },
                                                     matching: { matches(release, $0) })
            }
            if let animeGo { try await load(.animeGo(animeGo)) }
        case .animeGo:
            try await load(source)
        case .yummy(let title):
            let animeGo: AnimeGoTitle?
            if let hintedAnimeGo, matchesExternalTitles(hintedAnimeGo, title) { animeGo = hintedAnimeGo }
            else {
                animeGo = try await discoverAnimeGo(names: title.catalogTitleNames,
                                                     matching: { matchesExternalTitles($0, title) })
            }
            if let animeGo { try await load(.animeGo(animeGo)) }
        }

        switch source {
        case .aniLiberty(let release):
            if let hintedYummy, matchesYummy(release, hintedYummy) {
                try await load(.yummy(hintedYummy))
            } else if YummyAnime.shared.hasKey {
                var byID: [YummyTitle] = []
                if let id = release.shikimori?.id {
                    do { byID = try await YummyAnime.shared.titles(shikimoriID: id) }
                    catch { try Task.checkCancellation(); recordFailure("YummyAnime / внешний ID", error) }
                }
                if let match = uniqueMatch(byID, where: { matchesYummy(release, $0) }) {
                    try await load(.yummy(match))
                } else if let match = try await discoverYummy(names: [release.name.main, release.name.english].compactMap { $0 },
                                                               matching: { matchesYummy(release, $0) }) {
                    try await load(.yummy(match))
                }
            } else {
                discoveryDiagnostics.append("YummyAnime: поиск недоступен без ключа приложения")
            }
        case .animeGo(let title):
            if let hintedYummy, matchesExternalTitles(title, hintedYummy) {
                try await load(.yummy(hintedYummy))
            } else if let match = try await discoverYummy(names: title.searchNames,
                                                           matching: { matchesExternalTitles(title, $0) }) {
                try await load(.yummy(match))
            }
        case .yummy:
            try await load(source)
        }
        if merged.isEmpty, let primaryError { throw primaryError }
        try Task.checkCancellation()
        if useSharedCache, !merged.isEmpty, !hadExplicitDenial,
           cacheKey(requestedSource) == key {
            let snapshot = Snapshot(episodes: merged, sources: sources, diagnostics: discoveryDiagnostics)
            Self.titles.insert(snapshot, for: key, ttl: hadDiscoveryFailure ? 15 : 90)
        }
        return merged
    }

    func cachedOptions(for episode: CatalogEpisode, source: CatalogPlaybackSource) -> [PlaybackOption]? {
        let key = cacheKey(source)
        guard useSharedCache, activeKey == key, !hadExplicitDenial else { return nil }
        var result: [PlaybackOption] = []
        if let animeGo = sources.first(where: { $0.source.metadata.provider == .animeGo }),
           animeGo.episodes.contains(where: { $0.number == episode.number }) {
            let episodeKey = EpisodeKey(title: key, sourceID: animeGo.source.metadata.providerID, number: episode.number)
            result += Self.animeGoVoices.value(for: episodeKey) ?? []
        }
        if let yummy = sources.first(where: { $0.source.metadata.provider == .yummy }) {
            let episodeKey = EpisodeKey(title: key, sourceID: yummy.source.metadata.providerID, number: episode.number)
            result += Self.cvhVoices.value(for: episodeKey) ?? []
        }
        return result.isEmpty ? nil : result
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource) async throws -> [PlaybackOption] {
        try await options(for: episode, source: source, publish: { _ in })
    }

    func options(for episode: CatalogEpisode, source: CatalogPlaybackSource,
                 publish: ([PlaybackOption]) -> Void) async throws -> [PlaybackOption] {
        let key = cacheKey(source)
        var result = episode.options
        var lastError: Error?
        let candidates = sources.isEmpty ? [(source: source, episodes: [episode])] : sources
        let yummy = candidates.first { $0.source.metadata.provider == .yummy }
        let siblings = yummy?.episodes ?? []
        let animeGo = candidates.first { $0.source.metadata.provider == .animeGo }
        let matched = animeGo?.episodes.first { $0.number == episode.number }
        let cacheAllowed = useSharedCache && activeKey == key && !hadExplicitDenial
        if let animeGo, let matched {
            let episodeKey = EpisodeKey(title: key, sourceID: animeGo.source.metadata.providerID, number: episode.number)
            do {
                let variants: [PlaybackOption]
                if cacheAllowed, let cached = Self.animeGoVoices.value(for: episodeKey) {
                    variants = cached
                } else {
                    variants = try await CatalogPlaybackAPI.options(for: matched, source: animeGo.source)
                    try Task.checkCancellation()
                    if cacheAllowed && !hadExplicitDenial && key == cacheKey(source) {
                        Self.animeGoVoices.insert(variants, for: episodeKey, ttl: 90)
                    }
                }
                discoveryDiagnostics.append("AnimeGo / серия \(episode.number): вариантов \(variants.count), нативных \(variants.filter(\.isNative).count)")
                result += variants
                publish(orderedPlaybackOptions(result))
            } catch {
                try Task.checkCancellation()
                recordFailure("AnimeGo / озвучки", error)
                lastError = error
            }
        }
        if let yummy {
            let episodeKey = EpisodeKey(title: key, sourceID: yummy.source.metadata.providerID, number: episode.number)
            do {
                let extra: [PlaybackOption]
                if cacheAllowed, let cached = Self.cvhVoices.value(for: episodeKey) {
                    extra = cached
                } else {
                    extra = try await CVHPlaybackAPI.additionalVoices(episode.options, episode: episode.number, siblings: siblings)
                    try Task.checkCancellation()
                    if cacheAllowed && !hadExplicitDenial && key == cacheKey(source) {
                        Self.cvhVoices.insert(extra, for: episodeKey, ttl: 90)
                    }
                }
                result += extra
            } catch {
                try Task.checkCancellation()
                recordFailure("CVH / озвучки", error)
                lastError = error
            }
        }
        if result.isEmpty, let lastError { throw lastError }
        try Task.checkCancellation()
        return orderedPlaybackOptions(result)
    }

    func resolve(_ option: PlaybackOption) async throws -> PlaybackLocation {
        if option.isNative {
            return .direct(try await resolveNativeMedia(option).url)
        }
        return option.location
    }

    func resolveNativeMedia(_ option: PlaybackOption) async throws -> ResolvedNativeMedia {
        do {
            if case .deferred(let reference) = option.location, reference.resolver == .kodik {
                return try await KodikPlaybackAPI.streamWithMarkers(for: reference)
            }
            if case .embedded(let reference) = option.location {
                return try await CVHPlaybackAPI.media(for: reference)
            }
            guard case .direct(let url) = try await CatalogPlaybackAPI.resolve(option) else {
                throw URLError(.unsupportedURL)
            }
            return ResolvedNativeMedia(url: url, markers: option.skipMarkers,
                                       inspectAdaptiveQualities: option.quality == nil && (option.engine == .aniBoom || url.pathExtension.lowercased() == "m3u8"))
        } catch {
            if CatalogNetwork.isExplicitDenial(error) {
                hadExplicitDenial = true
                if let key = activeKey {
                    Self.titles.remove { $0 == key }
                    Self.removeVoiceCache(for: key)
                }
            }
            throw error
        }
    }
}

struct MediaQualityChoice: Identifiable, Equatable, Sendable {
    enum Location: Equatable, Sendable {
        case stream(URL)
        case adaptive(CGSize)
    }

    let height: Int
    let location: Location
    var id: Int { height }
    var label: String {
        switch location {
        case .stream: "\(height)p"
        case .adaptive: "До \(height)p"
        }
    }
}

/// Owns the lifecycle of a selected episode independently of its source.
@MainActor
@Observable
final class PlaybackSession {
    let source: CatalogPlaybackSource
    let player: AVPlayer = {
        let player = AVPlayer()
        player.preventsDisplaySleepDuringVideoPlayback = true
        return player
    }()
    private let history: WatchHistory
    private let provider: any PlaybackProviding
    private var requestID = UUID()
    @ObservationIgnored private let silence = PlaybackSilence()
    @ObservationIgnored private var audioObservation: AnyCancellable?
    private var catalogRequest = UUID()
    private var catalogLoading = false
    private var voiceTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var launchFromCatalogTask: Task<Void, Never>?
    private var voiceRequest = UUID()
    private var voiceEpisode: CatalogEpisode?
    private var voiceResults: [PlaybackOption] = []
    private var voiceError: Error?
    private var cachedVoiceIDs: Set<String> = []
    private var pendingStart = false
    private var initialPreference: PlaybackOption?
    var discoveringVoices: Bool { catalogLoading || voiceTask != nil }

    private let prepare: @MainActor (URL, AVPlayer, Double, Bool) async throws -> Void
    var failedOptionIDs = Set<String>()
    var verifiedOptionIDs = Set<String>()
    var optionFailures: [String: String] = [:]
    var playbackNotice: String?
    private var lastKnownPosition = 0.0
    private let preferenceDefaults: UserDefaults?
    private var preferredStudio: String?
    private var preferredProvider: String?

    private var voicePreferenceKey: String {
        let metadata = source.metadata
        if let id = metadata.shikimoriID { return "player.titleVoice.shiki.\(id)" }
        return "player.titleVoice.\(metadata.provider.rawValue).\(metadata.providerID)"
    }

    private var manualChoice: PlaybackOption?
    private var priorities: PlaybackPriorities { PlaybackPriorities(defaults: preferenceDefaults) }
    private var preferredPlayer: String?
    private var preferredQuality: Int?
    private var qualityTask: Task<Void, Never>?
    private var qualityOwner: UUID?
    private var defaultMediaURL: URL?
    private var currentMediaURL: URL?
    var mediaQualities: [MediaQualityChoice] = []
    var selectedMediaQuality: MediaQualityChoice?
    var discoveringQualities = false

    private func preferredMediaHeight(for option: PlaybackOption) -> Int? {
        guard option.voiceKey == preferredStudio, option.providerID.rawValue == preferredProvider,
              option.playerName == preferredPlayer else { return nil }
        return preferredQuality
    }

    private func rememberVoice(_ option: PlaybackOption) {
        preferredStudio = option.voiceKey
        preferredProvider = option.providerID.rawValue
        preferredPlayer = option.playerName
        preferredQuality = selectedMediaQuality?.height ?? option.quality
        var stored: [String: Any] = ["studio": option.voiceKey, "provider": option.providerID.rawValue,
                                     "player": option.playerName]
        if let preferredQuality { stored["quality"] = preferredQuality }
        preferenceDefaults?.set(stored, forKey: voicePreferenceKey)
    }

    private func matchingOption(_ previous: PlaybackOption, in options: [PlaybackOption]) -> PlaybackOption? {
        let studio = options.filter { $0.voiceKey == previous.voiceKey }
        let player = studio.filter { $0.providerID == previous.providerID && $0.playerName == previous.playerName }
        return player.first { $0.quality == previous.quality } ?? player.first ?? studio.first
    }

    private func rememberedOption(in options: [PlaybackOption]) -> PlaybackOption? {
        guard let preferredStudio else { return nil }
        let studio = options.filter { $0.voiceKey == preferredStudio }
        let provider = studio.filter { $0.providerID.rawValue == preferredProvider }
        let player = provider.filter { preferredPlayer == nil || $0.playerName == preferredPlayer }
        return player.first { $0.quality == preferredQuality } ?? player.first ?? provider.first ?? studio.first
    }

    var episodes: [CatalogEpisode] = []
    var selectedEpisode: CatalogEpisode?
    var options: [PlaybackOption] = []
    var selectedOption: PlaybackOption?
    var nativeOptions: [PlaybackOption] { options.filter(\.isNative) }
    var selectedSkipMarkers: PlaybackSkipMarkers {
        if let marks = selectedOption?.skipMarkers, marks.hasMarkers { return marks }
        return PlaybackSkipMarkers(opening: selectedEpisode?.opening, ending: selectedEpisode?.ending)
    }
    var selectedSkipMarkersVerified: Bool {
        selectedOption?.skipMarkers?.hasMarkers == true || selectedOption?.providerID == .aniLiberty
    }
    // Kept for compatibility with the existing tests; native playback never sets an embed URL.
    var embeddedURL: URL?
    var loading = false
    var error: String?
    var showingPlayer = false
    var voiceGroups: [PlaybackVoiceGroup] { playbackVoiceGroups(options) }
    var showUnavailableVoices = false
    var unavailableVoiceCount: Int {
        voiceGroups.filter { !isVoiceAvailable($0) }.count
    }
    var visibleVoiceGroups: [PlaybackVoiceGroup] {
        voiceGroups.filter { showUnavailableVoices || isVoiceAvailable($0) }
    }
    func isVoiceAvailable(_ group: PlaybackVoiceGroup) -> Bool {
        preferredOption(for: group) != nil
    }
    var selectedVoiceGroup: PlaybackVoiceGroup? {
        voiceGroups.first { $0.id == selectedOption?.voiceKey }
    }

    func preferredOption(for group: PlaybackVoiceGroup) -> PlaybackOption? {
        let native = group.variants.filter { $0.isNative && !failedOptionIDs.contains($0.id) }
        if let selectedOption, selectedOption.voiceKey == group.id,
           let current = native.first(where: { $0.id == selectedOption.id }) { return current }
        return rememberedOption(in: native)
            ?? native.first { verifiedOptionIDs.contains($0.id) }
            ?? native.first { $0.engine == .directMedia }
            ?? native.first
    }

    init(source: CatalogPlaybackSource, provider: (any PlaybackProviding)? = nil,
         history: WatchHistory? = nil, autoStart: Bool = false,
         voiceDefaults: UserDefaults? = nil,
         prepare: (@MainActor (URL, AVPlayer, Double, Bool) async throws -> Void)? = nil) {
        self.source = source
        self.provider = provider ?? CatalogPlaybackProvider()
        self.history = history ?? WatchHistory.shared
        self.preferenceDefaults = voiceDefaults ?? (history == nil ? .standard : nil)
        self.showingPlayer = autoStart
        self.loading = autoStart
        self.prepare = prepare ?? { [silence] url, player, position, autoplay in
            try await DirectPlaybackPreparation.start(url, player: player, position: position, autoplay: autoplay,
                                                      beforePlay: silence.pausePreviousPlayer)
        }
        let stored = preferenceDefaults?.dictionary(forKey: voicePreferenceKey)
        preferredStudio = stored?["studio"] as? String
        preferredProvider = stored?["provider"] as? String
        preferredPlayer = stored?["player"] as? String
        preferredQuality = stored?["quality"] as? Int
        audioObservation = player.publisher(for: \.timeControlStatus)
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let status = self.player.timeControlStatus
                if !self.showingPlayer {
                    self.silence.end()
                } else if status == .playing && !self.silence.begin() {
                    self.playbackNotice = "Не удалось отключить звук других приложений."
                }
                // Keep silence through pauses and buffering until closePlayer().
            }
    }

    private(set) var animeGoDescription: String?

    var presentation: TitlePresentation {
        TitlePresentation(source.metadata, descriptionOverride: animeGoDescription)
    }

    /// The synopsis is optional metadata; loading or failing to load it must
    /// never delay episode discovery or native playback.
    func loadDescription(fetch: ((URLRequest) async throws -> (Data, URLResponse))? = nil) async {
        guard case .animeGo(let title) = source, animeGoDescription == nil else { return }
        do {
            let value = try await AnimeGoSearch.description(for: title, fetch: fetch)
            guard !Task.isCancelled else { return }
            animeGoDescription = value
        } catch {
            // The description is optional. Leave playback and its errors alone.
        }
    }

    private(set) var releaseSchedule: ReleaseSchedule?
    private var verifiedPlaceholder = false
    private(set) var awaitingMovieVideo = false

    var isAnnouncement: Bool {
        if releaseSchedule?.status == .anons { return true }
        if let first = releaseSchedule?.nextEpisodeNumber(), first == 1, releaseSchedule?.episodesAired == 0 { return true }
        if episodes.contains(where: { !$0.options.isEmpty }) { return false }
        return source.announced || verifiedPlaceholder || AnnouncementIndex.shared.contains(source.suggestion)
    }

    var premiereLabel: String {
        if let day = AnnouncementIndex.shared.broadcast(for: source.suggestion) {
            return "1-я серия в Японии · " + day
        }
        return premiere.map { "Премьера · " + $0 } ?? "Дата премьеры пока не объявлена"
    }

    var premiere: String? {
        if let date = releaseSchedule?.nextAirDate {
            return date.formatted(.dateTime.day().month(.wide).year().hour().minute().locale(Locale(identifier: "ru_RU")))
        }
        if let day = AnnouncementIndex.calendarDate(releaseSchedule?.airedOn) { return day }
        if case .yummy(let title) = source, let timestamp = title.airing?.next_date, timestamp > 0 {
            return Date(timeIntervalSince1970: timestamp).formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU")))
        }
        return AnnouncementIndex.shared.date(for: source.suggestion)
    }

    private func updateAvailability() {
        guard history.outbox != nil else { return }
        if isAnnouncement {
            AnnouncementIndex.shared.record(source.suggestion, date: premiere)
        } else if episodes.contains(where: { !$0.options.isEmpty }) {
            AnnouncementIndex.shared.released(source.suggestion)
        }
    }


    var releaseStatus: ReleaseStatus? {
        if isAnnouncement { return .anons }
        if let status = releaseSchedule?.status { return status }
        if case .aniLiberty(let release) = source, let ongoing = release.isOngoing {
            return ongoing ? .ongoing : .released
        }
        return nil
    }

    func loadReleaseSchedule(knownID: Int?, fetch: (() async throws -> ReleaseSchedule?)? = nil) async {
        let load = fetch ?? { try await ShikimoriClient.schedule(for: self.source.metadata, knownID: knownID) }
        guard let schedule = try? await load(), !Task.isCancelled else { return }
        releaseSchedule = schedule
        updateAvailability()
        if let selectedEpisode, showingPlayer, schedule.upcoming(selectedEpisode.number) != nil {
            closePlayer()
        }
        if !showingPlayer, let preferredEpisode { discoverVoices(for: preferredEpisode) }
    }

    var upcomingEpisodes: [Double: UpcomingEpisode] {
        let numbers = displayedEpisodes.map(\.number)
        return Dictionary(uniqueKeysWithValues: Set(numbers).compactMap { number in
            releaseSchedule?.upcoming(number).map { (number, $0) }
        })
    }

    var displayedEpisodes: [CatalogEpisode] {
        guard !isAnnouncement else { return [] }
        guard let next = releaseSchedule?.nextEpisodeNumber(), !episodes.contains(where: { $0.number == Double(next) }) else {
            return episodes
        }
        let row = CatalogEpisode(id: "scheduled:\(next)", number: Double(next), options: [])
        return (episodes + [row]).sorted { $0.number < $1.number }
    }

    var playableEpisodes: [CatalogEpisode] {
        guard !isAnnouncement else { return [] }
        return episodes.filter { (!$0.placeholder || !$0.playbackSites.isEmpty) && releaseSchedule?.upcoming($0.number) == nil }
    }

    var linkedRelease: Release? {
        if case .aniLiberty(let release) = source { return release }
        guard !episodes.isEmpty || source.announced, let release = (provider as? CatalogPlaybackProvider)?.linkedRelease,
              source.metadata.confirmsIdentity(with: CatalogTitleMetadata(release)) else { return nil }
        return release
    }
    var linkedAnimeGo: AnimeGoTitle? {
        if case .animeGo(let title) = source { return title }
        guard !catalogLoading, let title = (provider as? CatalogPlaybackProvider)?.linkedAnimeGo,
              source.metadata.confirmsIdentity(with: CatalogTitleMetadata(title)) else { return nil }
        return title
    }

    var shikimoriID: Int? { source.metadata.shikimoriID ?? linkedRelease?.shikimori?.id ?? releaseSchedule?.id }

    func inheritPlayback(from previous: PlaybackSession) {
        manualChoice = previous.manualChoice
        if let voice = previous.selectedOption {
            preferredStudio = voice.voiceKey
            preferredProvider = voice.providerID.rawValue
            preferredPlayer = voice.playerName
            preferredQuality = previous.selectedMediaQuality?.height ?? voice.quality
        }
        player.volume = previous.player.volume
        player.isMuted = previous.player.isMuted
        player.defaultRate = previous.player.defaultRate
    }


    func voiceFailureDetail(for group: PlaybackVoiceGroup) -> String? {
        let failures = group.variants.compactMap { option -> String? in
            let reason: String
            if let failure = optionFailures[option.id] {
                reason = failure
            } else if let reference = option.webReference {
                if normalizedPlayerName(reference.player) == "Kodik", let url = reference.embedURL {
                    if !KodikPlaybackAPI.supports(url) {
                        reason = "Формат ссылки Kodik не поддерживается нативным адаптером"
                    } else {
                        reason = "Нет подтверждённого контекста источника для нативного запуска"
                    }
                } else {
                    reason = "Источник предоставил только веб-плеер; прямой поток не предоставлен"
                }
            } else { return nil }
            return option.providerID.rawValue + " · " + option.playerName + ": " + reason
        }
        let unique = Array(Set(failures)).sorted()
        return unique.isEmpty ? nil : unique.joined(separator: "; ")
    }

    var voiceFailureReport: String {
        voiceGroups.compactMap { group in
            voiceFailureDetail(for: group).map { group.name + ": " + $0 }
        }.joined(separator: "\n")
    }

    /// Copy the complete discovery report even when another provider plays,
    /// or when AnimeGo never returned any voice options.
    var completeDiagnosticReport: String {
        let providers = Set(options.map { $0.providerID.rawValue }).sorted().joined(separator: ", ")
        let voices = voiceFailureReport
        let counts = Dictionary(grouping: options, by: \.providerID).map { provider, variants in
            "\(provider.rawValue): всего \(variants.count), нативных \(variants.filter(\.isNative).count)"
        }.sorted()
        let context = [
            "Тайтл: " + source.metadata.title,
            "Основной источник: " + source.metadata.provider.rawValue,
            "Серия: " + (selectedEpisode.map { String($0.number) } ?? "не выбрана"),
            "Выбранный источник: " + (selectedOption?.providerID.rawValue ?? "нет")
        ]
        let diagnostics = context + counts + provider.discoveryDiagnostics
            + (voices.isEmpty ? [] : ["Причины по озвучкам:\n" + voices])
        return makePlaybackDiagnosticReport(error: error ?? playbackNotice ?? "Диагностика воспроизведения",
                                            discovery: diagnostics, providers: providers, optionCount: nativeOptions.count)
    }

    var playbackDiagnosticReport: String? {
        error == nil ? nil : completeDiagnosticReport
    }

    var playbackWebsite: URL? {
        options.compactMap { $0.webReference?.playablePageURL }.first
            ?? source.metadata.websiteURL.flatMap { url in
                isYummyProviderPage(url) || isAnimeGoProviderPage(url) ? url : nil
            }
    }

    var playbackErrorSummary: String? {
        guard let error else { return nil }
        let summary = playbackFailureSummary(error: error, diagnostics: provider.discoveryDiagnostics)
        if provider.discoveryDiagnostics.contains(CatalogNetwork.animeGoVPNHint) {
            return summary + "\n" + CatalogNetwork.animeGoVPNHint
        }
        return summary
    }

    var bookmark: BookmarkTitle {
        var item = source.suggestion.bookmark
        item.libertyID = linkedRelease?.id
        item.libertyPoster = linkedRelease?.posterURL?.absoluteString
        if let match = (provider as? CatalogPlaybackProvider)?.linkedYummy,
           source.metadata.confirmsIdentity(with: CatalogTitleMetadata(match)) {
            item.yummyID = match.id
        }
        return item
    }

    private var historyID: Int? {
        switch source {
        case .aniLiberty(let release): release.id
        case .animeGo(let title): title.path.split(separator: "-").last.flatMap { Int($0) }.map { -$0 }
        case .yummy(let title): title.id > 0 ? Int.min + title.id : nil
        }
    }

    private func historyEpisodeID(_ episode: CatalogEpisode) -> String {
        switch source {
        case .aniLiberty:
            return episode.id.hasPrefix("aniliberty:") ? String(episode.id.dropFirst("aniliberty:".count)) : episode.id
        case .animeGo:
            return episode.number.formatted(.number.locale(Locale(identifier: "en_US_POSIX")))
        case .yummy:
            return episode.id
        }
    }

    var titleProgress: WatchProgress? {
        historyID.flatMap { history.progress(for: $0) }
    }

    var completedEpisodeIDs: Set<String> {
        guard let progress = titleProgress else { return [] }
        return Set(episodes.filter { progress.isCompleted(historyEpisodeID($0)) }.map(\.id))
    }

    var episodeProgress: [String: Double] {
        guard let progress = titleProgress else { return [:] }
        return Dictionary(episodes.compactMap { episode -> (String, Double)? in
            guard let saved = progress.position(for: historyEpisodeID(episode)), saved.fraction > 0 else { return nil }
            return (episode.id, saved.fraction)
        }, uniquingKeysWith: { first, _ in first })
    }

    func resetTitleHistory() {
        guard let id = historyID, !showingPlayer, !loading else { return }
        history.reset(releaseID: id)
        lastKnownPosition = 0
        selectedEpisode = nil
    }

    func load() async {
        guard !catalogLoading else { return }
        let current = UUID()
        catalogRequest = current
        catalogLoading = true
        defer {
            if catalogRequest == current {
                catalogLoading = false
                if !Task.isCancelled { scheduleInitialPlayback() }
            }
        }
        awaitingMovieVideo = false
        if !showingPlayer { error = nil }
        var published = false
        do {
            let result = try await provider.episodes(for: source) { [self] partial in
                guard catalogRequest == current, !Task.isCancelled else { return }
                published = true
                publishEpisodes(partial)
            }
            guard catalogRequest == current, !Task.isCancelled else { return }
            if case .yummy(let movie) = source {
                awaitingMovieVideo = movie.type?.alias == "movie" && movie.animeStatus?.alias == "released" && result.isEmpty
            }
            verifiedPlaceholder = result.isNominalPremiere
            if !published || episodes != result { publishEpisodes(result) }
            updateAvailability()
            if isAnnouncement && showingPlayer { closePlayer() }
        } catch {
            guard catalogRequest == current, !Task.isCancelled else { return }
            if episodes.isEmpty { self.error = error.localizedDescription }
        }
        if showingPlayer, selectedEpisode == nil, !episodes.isEmpty {
            launchPreferredEpisode(allowFallback: true)
        }
    }

    private var preferredEpisode: CatalogEpisode? {
        playableEpisodes.first { $0.number == titleProgress?.episodeNumber } ?? playableEpisodes.first
    }

    private func launchPreferredEpisode(allowFallback: Bool) {
        guard launchFromCatalogTask == nil, selectedEpisode == nil, showingPlayer,
              let episode = preferredEpisode,
              allowFallback || titleProgress == nil || episode.number == titleProgress?.episodeNumber else { return }
        launchFromCatalogTask = Task { await open(episode) }
    }

    private func publishEpisodes(_ values: [CatalogEpisode]) {
        episodes = values
        if showingPlayer, let selectedEpisode,
           let updated = values.first(where: { $0.number == selectedEpisode.number }) {
            self.selectedEpisode = updated
            discoverVoices(for: updated, refresh: true)
        } else if let preferredEpisode {
            discoverVoices(for: preferredEpisode, refresh: true)
            launchPreferredEpisode(allowFallback: false)
        }
    }

    func startPlaybackFromHistory() async {
        guard showingPlayer else { return }
        await load()
        guard showingPlayer, !Task.isCancelled else { return }
        if isAnnouncement { closePlayer(); return }
        if playableEpisodes.isEmpty {
            if error == nil {
                error = displayedEpisodes.isEmpty ? "Не удалось найти серии для сохранённого тайтла." : "Серии ещё не вышли."
            }
            loading = false
            return
        }
        await launchFromCatalogTask?.value
        if selectedEpisode == nil { await openPreferredEpisode() }
        if pendingStart {
            await voiceTask?.value
            await startupTask?.value
        }
    }

    func openPreferredEpisode() async {
        if let preferredEpisode { await open(preferredEpisode) }
    }

    private func discoverVoices(for episode: CatalogEpisode, refresh: Bool = false) {
        guard refresh || voiceEpisode != episode else { return }
        voiceTask?.cancel()
        let current = UUID()
        voiceRequest = current
        let sameEpisode = voiceEpisode?.number == episode.number
        voiceEpisode = episode
        voiceError = nil
        let cached = provider.cachedOptions(for: episode, source: source) ?? []
        cachedVoiceIDs = Set(cached.map(\.id))
        // Keep choices from earlier stages usable while the next source loads.
        voiceResults = orderedPlaybackOptions(episode.options + cached + (sameEpisode ? voiceResults : []))
        voiceTask = Task { [self] in
            defer {
                if voiceRequest == current {
                    voiceTask = nil
                    PlaybackPriorities.rememberAvailable(voiceResults, defaults: preferenceDefaults)
                    scheduleInitialPlayback()
                }
            }
            do {
                let result = try await provider.options(for: episode, source: source) { partial in
                    guard voiceRequest == current, !Task.isCancelled else { return }
                    publishVoices(partial)
                }
                guard voiceRequest == current, !Task.isCancelled else { return }
                publishVoices(result)
            } catch {
                guard voiceRequest == current, !Task.isCancelled else { return }
                voiceError = error
                publishVoices(episode.options)
            }
        }
        publishVoices(voiceResults)
    }

    private func publishVoices(_ values: [PlaybackOption]) {
        voiceResults = orderedPlaybackOptions(values)
        guard showingPlayer, selectedEpisode?.number == voiceEpisode?.number else { return }
        options = orderedPlaybackOptions(voiceResults + (selectedOption.map { [$0] } ?? []))
        scheduleInitialPlayback()
    }

    private func scheduleInitialPlayback() {
        guard pendingStart, startupTask == nil, let episode = selectedEpisode else { return }
        let available = nativeOptions.filter { !failedOptionIDs.contains($0.id) }
        let savedOption = titleProgress.flatMap { progress in
            available.first { savedName($0) == progress.voice }
        }
        let previous = initialPreference.flatMap { matchingOption($0, in: available) }
        let remembered = rememberedOption(in: available)
        let cached = available.first { cachedVoiceIDs.contains($0.id) }
        let sourceDefault = available.first { $0.providerID == source.metadata.provider }
        let ordinary = remembered ?? previous ?? savedOption ?? cached ?? sourceDefault ?? available.first
        let preferences = priorities
        let manual = manualChoice.flatMap { matchingOption($0, in: available) }
        let sorted = preferences.ordered(available)
        let best = sorted.first
        // A fast partial response must not win over a higher-ranked source
        // still being discovered. With no preferences, keep instant startup.
        if preferences.enabled && discoveringVoices && manual == nil {
            guard let best, preferences.rank(best) == (0, 0) else { return }
        }
        let ranked = preferences.enabled ? best : nil
        guard let option = manual ?? ranked ?? ordinary else {
            if !discoveringVoices {
                pendingStart = false
                loading = false
                if error == nil {
                    error = voiceError?.localizedDescription ?? (options.isEmpty
                        ? "Источники не вернули вариантов для этой серии."
                        : "Источники вернули \(options.count) вариантов, но ни одного совместимого нативного потока.")
                }
            }
            return
        }
        let current = requestID
        let position = titleProgress?.resumePosition(for: historyEpisodeID(episode)) ?? 0
        lastKnownPosition = position
        startupTask = Task { [self] in
            await tryCandidates(option, position: position, autoplay: true, request: current, allowOtherVoices: true,
                                preferExactFirst: preferences.enabled || remembered != nil || previous != nil || savedOption != nil || cached != nil,
                                rankFallbacks: preferences.enabled)
            guard requestID == current, !Task.isCancelled else { return }
            startupTask = nil
            if selectedOption != nil {
                restartCompletedHistory(for: selectedEpisode ?? episode)
                pendingStart = false
                loading = false
            } else {
                if discoveringVoices { error = nil }
                scheduleInitialPlayback()
            }
        }
    }

    private func restartCompletedHistory(for episode: CatalogEpisode) {
        guard let id = historyID else { return }
        history.restartCompletedEpisode(releaseID: id, episodeID: historyEpisodeID(episode), episodeNumber: episode.number)
    }

    func open(_ episode: CatalogEpisode) async {
        guard !isAnnouncement, !episode.placeholder || !episode.playbackSites.isEmpty, releaseSchedule?.upcoming(episode.number) == nil, !episode.id.hasPrefix("scheduled:") else { return }
        if selectedEpisode?.id == episode.id, player.currentItem?.status == .readyToPlay {
            showingPlayer = true
            if titleProgress?.isCompleted(historyEpisodeID(episode)) == true {
                let current = requestID
                let item = player.currentItem
                loading = true
                player.pause()
                let finished = await player.seek(to: .zero)
                guard requestID == current, player.currentItem === item, !Task.isCancelled else { return }
                if finished {
                    restartCompletedHistory(for: episode)
                    lastKnownPosition = 0
                }
                loading = false
            }
            player.play()
            return
        }
        initialPreference = selectedOption
        saveProgress()
        let current = UUID()
        requestID = current
        startupTask?.cancel()
        startupTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        embeddedURL = nil
        selectedEpisode = episodes.first { $0.number == episode.number } ?? episode
        selectedOption = nil
        options = []
        resetMediaQualities()
        failedOptionIDs = []
        verifiedOptionIDs = []
        optionFailures = [:]
        playbackNotice = nil
        lastKnownPosition = 0
        showingPlayer = true
        loading = true
        error = nil
        pendingStart = true
        if let selectedEpisode {
            discoverVoices(for: selectedEpisode)
            publishVoices(voiceResults)
        }
        while requestID == current, pendingStart, !Task.isCancelled {
            if let startupTask { await startupTask.value }
            else if let voiceTask { await voiceTask.value }
            else { break }
        }
    }

    func select(_ option: PlaybackOption, exact: Bool = false) async {
        guard !loading, option.isNative else { return }
        // Selecting the current variant is a no-op, even when playback is paused.
        // Do not replace the AVPlayerItem or request another temporary stream.
        guard selectedOption?.id != option.id || player.currentItem?.status == .failed else { return }
        saveProgress()
        let currentPosition = player.currentTime().seconds
        let position = player.currentItem != nil && currentPosition.isFinite && currentPosition >= 0 ? currentPosition : lastKnownPosition
        lastKnownPosition = position
        let previousItem = player.currentItem
        let previousOption = selectedOption
        let autoplay = previousItem == nil || player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let current = UUID()
        requestID = current
        loading = true
        error = nil
        playbackNotice = nil
        await tryCandidates(option, position: position, autoplay: autoplay, request: current,
                            allowOtherVoices: false, onlyPreferred: exact)
        guard requestID == current, !Task.isCancelled else { return }
        if error != nil, let previousItem, let previousOption, !failedOptionIDs.contains(previousOption.id) {
            player.replaceCurrentItem(with: previousItem)
            selectedOption = previousOption
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            guard requestID == current, !Task.isCancelled else { return }
            if autoplay { player.play() }
            playbackNotice = exact
                ? "\(option.playerName) · \(option.qualityLabel) недоступно."
                : "Озвучка \(option.studio) недоступна. Продолжаем \(previousOption.studio)."

            error = nil
        }
        if let selectedOption, selectedOption.id != previousOption?.id, error == nil {
            rememberVoice(selectedOption)
            manualChoice = selectedOption
        }
        loading = false
    }

    func retryUnavailable(voiceKey: String? = nil, resume: Bool = false) async {
        guard !loading, !catalogLoading else { return }
        guard let episode = selectedEpisode else {
            if showingPlayer {
                provider.invalidateCache()
                await startPlaybackFromHistory()
            }
            return
        }
        let preferred = voiceKey.flatMap { key in nativeOptions.first { $0.voiceKey == key } }
            ?? selectedOption ?? nativeOptions.first
        let previousItem = player.currentItem
        let previousOption = selectedOption
        let currentPosition = player.currentTime().seconds
        if previousItem != nil, currentPosition.isFinite, currentPosition >= 0 { lastKnownPosition = currentPosition }
        let position = lastKnownPosition
        let autoplay = resume || previousItem == nil || player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        saveProgress()
        let current = UUID()
        requestID = current
        loading = true
        error = nil
        playbackNotice = nil
        failedOptionIDs.removeAll()
        verifiedOptionIDs.removeAll()
        optionFailures.removeAll()
        voiceRequest = UUID()
        voiceTask?.cancel()
        voiceTask = nil
        voiceEpisode = nil
        voiceResults = []
        provider.invalidateCache()
        do {
            let refreshed = try await provider.episodes(for: source)
            guard requestID == current, !Task.isCancelled else { return }
            if let match = refreshed.first(where: { $0.number == episode.number }) {
                let freshOptions = try await provider.options(for: match, source: source)
                guard requestID == current, !Task.isCancelled else { return }
                episodes = refreshed
                selectedEpisode = match
                options = orderedPlaybackOptions(freshOptions)
                voiceEpisode = match
                voiceResults = options
            }
        } catch {
            guard requestID == current, !Task.isCancelled else { return }
        }
        guard requestID == current, !Task.isCancelled else { return }
        let matched = preferred.flatMap { old in
            nativeOptions.first { $0.id == old.id } ?? nativeOptions.first { $0.voiceKey == old.voiceKey }
        }
        let choice = matched ?? nativeOptions.first { voiceKey == nil || $0.voiceKey == voiceKey }
        if let choice {
            await tryCandidates(choice, position: position, autoplay: autoplay, request: current, allowOtherVoices: voiceKey == nil)
        } else {
            error = "Для этой серии нет доступных вариантов воспроизведения."
        }
        guard requestID == current, !Task.isCancelled else { return }
        if error != nil, let previousItem, let previousOption, previousItem.status == .readyToPlay {
            player.replaceCurrentItem(with: previousItem)
            selectedOption = previousOption
            // A successful existing item can keep playing even if a partial
            // catalogue refresh omitted its provider. Keep its menu row too.
            if !options.contains(where: { $0.id == previousOption.id }) {
                options = orderedPlaybackOptions(options + [previousOption])
            }
            await player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            guard requestID == current, !Task.isCancelled else { return }
            if autoplay { player.play() }
            failedOptionIDs.remove(previousOption.id)
            optionFailures[previousOption.id] = nil
            verifiedOptionIDs.insert(previousOption.id)
            let reason = preferred.flatMap { optionFailures[$0.id] }.map { " (" + $0 + ")" } ?? ""
            playbackNotice = "Проверка новых ссылок не удалась\(reason). Продолжаем предыдущий поток."
            error = nil
        }
        loading = false
    }

    var hasAlternative: Bool {
        guard let selectedOption else { return false }
        return nativeOptions.contains { $0.id != selectedOption.id && $0.voiceKey == selectedOption.voiceKey && !failedOptionIDs.contains($0.id) }
    }

    func recoverFailedItem(force: Bool = false) async {
        guard showingPlayer, !loading, let selectedOption, force || player.currentItem?.status == .failed else { return }
        failedOptionIDs.insert(selectedOption.id)
        verifiedOptionIDs.remove(selectedOption.id)
        if let failure = player.currentItem?.error { optionFailures[selectedOption.id] = Self.failureCode(failure) }
        else { optionFailures[selectedOption.id] = "AVPlayerItem: поток прерван" }
        let seconds = player.currentTime().seconds
        if seconds.isFinite, seconds > 0 { lastKnownPosition = seconds }
        let current = UUID()
        requestID = current
        loading = true
        await tryCandidates(selectedOption, position: lastKnownPosition, autoplay: true, request: current, allowOtherVoices: false)
        if requestID == current { loading = false }
    }

    private struct ResolvedCandidate: Sendable {
        let index: Int
        let media: ResolvedNativeMedia?
        let failure: String?
    }

    private func resolveCandidate(_ option: PlaybackOption, index: Int) async -> ResolvedCandidate {
        do {
            try Task.checkCancellation()
            let budget: Duration
            switch option.engine {
            case .cvh: budget = .seconds(24)
            case .kodik: budget = .seconds(15)
            default: budget = .seconds(7)
            }
            let timeoutDomain = option.engine == .cvh ? "CVH.Resolve.Timeout" : NSURLErrorDomain
            let media = try await withThrowingTaskGroup(of: ResolvedNativeMedia.self) { group in
                group.addTask { @MainActor in try await self.provider.resolveNativeMedia(option) }
                group.addTask {
                    try await Task.sleep(for: budget)
                    throw NSError(domain: timeoutDomain,
                                  code: URLError.timedOut.rawValue)
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw URLError(.resourceUnavailable) }
                return first
            }
            let url = media.url
            guard url.scheme?.lowercased() == "https", url.host != nil else {
                throw URLError(.unsupportedURL)
            }
            try Task.checkCancellation()
            return ResolvedCandidate(index: index, media: media, failure: nil)
        } catch {
            return ResolvedCandidate(index: index, media: nil, failure: Self.failureCode(error))
        }
    }

    private func recordCandidateFailure(_ option: PlaybackOption, reason: String) {
        failedOptionIDs.insert(option.id)
        verifiedOptionIDs.remove(option.id)
        optionFailures[option.id] = reason
    }

    /// The AVPlayer must never be mutated by competing network tasks.
    private func playResolved(_ resolved: ResolvedCandidate, option: PlaybackOption,
                              preferred: PlaybackOption, position: Double, autoplay: Bool,
                              request: UUID) async -> Bool {
        guard requestID == request, !Task.isCancelled else { return false }
        guard let media = resolved.media else {
            recordCandidateFailure(option, reason: "Получение потока: " + (resolved.failure ?? "нет потока"))
            return false
        }
        do {
            player.pause()
            embeddedURL = nil
            let desiredHeight = preferredMediaHeight(for: option)
            var restored = desiredHeight.flatMap { height in
                media.streamsByQuality[height].map { MediaQualityChoice(height: height, location: .stream($0)) }
            }
            var url = desiredHeight.flatMap { media.streamsByQuality[$0] } ?? media.url
            do {
                try await prepare(url, player, position, autoplay)
            } catch {
                guard requestID == request, !Task.isCancelled, url != media.url else { throw error }
                url = media.url
                restored = nil
                try await prepare(url, player, position, autoplay)
            }
            guard requestID == request, !Task.isCancelled else { return false }
            var selected = option
            if let markers = media.markers, markers.hasMarkers {
                selected.skipMarkers = markers
                if let index = options.firstIndex(where: { $0.id == option.id }) {
                    options[index] = selected
                }
            }
            selectedOption = selected
            loadMediaQualities(media, currentURL: url, restored: restored, desiredHeight: desiredHeight)
            if preferredStudio == nil { rememberVoice(selected) }
            verifiedOptionIDs.insert(option.id)
            failedOptionIDs.remove(option.id)
            optionFailures[option.id] = nil
            error = nil
            if option.id != preferred.id {
                playbackNotice = "Выбран доступный вариант: \(option.studio) · \(option.qualityLabel)."
            }
            return true
        } catch {
            guard requestID == request, !Task.isCancelled else { return false }
            recordCandidateFailure(option, reason: "AVPlayer: " + Self.failureCode(error))
            return false
        }
    }

    private func resetMediaQualities() {
        qualityTask?.cancel()
        qualityTask = nil
        qualityOwner = nil
        defaultMediaURL = nil
        currentMediaURL = nil
        mediaQualities = []
        selectedMediaQuality = nil
        discoveringQualities = false
    }

    private func loadMediaQualities(_ media: ResolvedNativeMedia, currentURL: URL,
                                    restored: MediaQualityChoice?, desiredHeight: Int?) {
        resetMediaQualities()
        defaultMediaURL = media.url
        currentMediaURL = currentURL
        mediaQualities = media.streamsByQuality.map { MediaQualityChoice(height: $0.key, location: .stream($0.value)) }
            .sorted { $0.height > $1.height }
        selectedMediaQuality = restored
        guard media.inspectAdaptiveQualities || !media.alternateVideoURLs.isEmpty else { return }
        let owner = UUID()
        qualityOwner = owner
        discoveringQualities = true
        qualityTask = Task { [self] in
            defer {
                if qualityOwner == owner {
                    discoveringQualities = false
                    qualityTask = nil
                }
            }
            await withTaskGroup(of: [MediaQualityChoice].self) { group in
                if media.inspectAdaptiveQualities {
                    group.addTask { await Self.adaptiveQualities(for: media.url) }
                }
                for url in Set(media.alternateVideoURLs) {
                    group.addTask {
                        guard let quality = await Self.videoQuality(for: url) else { return [] }
                        return [quality]
                    }
                }
                for await choices in group {
                    guard qualityOwner == owner, !Task.isCancelled else { return }
                    for choice in choices {
                        if let index = mediaQualities.firstIndex(where: { $0.height == choice.height }) {
                            if mediaQualities[index] != selectedMediaQuality,
                               case .adaptive = mediaQualities[index].location, case .stream = choice.location {
                                mediaQualities[index] = choice
                            }
                        } else {
                            mediaQualities.append(choice)
                        }
                    }
                    mediaQualities.sort { $0.height > $1.height }
                }
            }
            guard qualityOwner == owner, !Task.isCancelled, !loading,
                  selectedMediaQuality == nil, let desiredHeight,
                  let choice = mediaQualities.first(where: { $0.height == desiredHeight }) else { return }
            await applyMediaQuality(choice, remember: false)
        }
    }

    private nonisolated static func adaptiveQualities(for url: URL) async -> [MediaQualityChoice] {
        let asset = AVURLAsset(url: url)
        guard let variants = try? await asset.load(.variants) else { return [] }
        return variants.compactMap { variant in
            guard let size = variant.videoAttributes?.presentationSize,
                  let height = Int(exactly: size.height), height > 0 else { return nil }
            return MediaQualityChoice(height: height, location: .adaptive(size))
        }
    }

    private nonisolated static func videoQuality(for url: URL) async -> MediaQualityChoice? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let height = Int(exactly: size.height), height > 0 else { return nil }
        return MediaQualityChoice(height: height, location: .stream(url))
    }

    func selectMediaQuality(_ choice: MediaQualityChoice?) async {
        await applyMediaQuality(choice, remember: true)
    }

    private func applyMediaQuality(_ choice: MediaQualityChoice?, remember: Bool) async {
        guard !loading, let option = selectedOption, let defaultMediaURL,
              selectedMediaQuality != choice else { return }
        let url: URL
        let limit: CGSize
        switch choice?.location {
        case .stream(let stream):
            url = stream
            limit = .zero
        case .adaptive(let size):
            url = defaultMediaURL
            limit = size
        case nil:
            url = defaultMediaURL
            limit = .zero
        }
        let previousItem = player.currentItem
        if currentMediaURL != url {
            saveProgress()
            let seconds = player.currentTime().seconds
            let position = seconds.isFinite && seconds >= 0 ? seconds : lastKnownPosition
            let autoplay = player.rate != 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            let current = requestID
            loading = true
            defer { if requestID == current { loading = false } }
            do {
                player.pause()
                try await prepare(url, player, position, autoplay)
                guard requestID == current, !Task.isCancelled else { return }
            } catch {
                guard requestID == current, !Task.isCancelled else { return }
                player.replaceCurrentItem(with: previousItem)
                if autoplay { player.play() }
                playbackNotice = "Не удалось переключить качество на \(choice?.label ?? "Авто")."
                return
            }
        }
        player.currentItem?.preferredMaximumResolution = limit
        currentMediaURL = url
        selectedMediaQuality = choice
        playbackNotice = nil
        if remember { rememberVoice(option) }
    }

    /// Resolve up to four independent alternatives concurrently, then try
    /// resolved URLs as they arrive. Only one URL is ever handed to AVPlayer
    /// at a time; cancel outstanding lookups when playback is confirmed.
    private func tryParallelCandidates(_ candidates: [PlaybackOption], preferred: PlaybackOption,
                                       position: Double, autoplay: Bool, request: UUID) async -> Bool {
        guard !candidates.isEmpty else { return false }
        return await withTaskGroup(of: ResolvedCandidate.self) { group in
            var next = 0
            let limit = min(4, candidates.count)
            for index in 0..<limit {
                let option = candidates[index]
                group.addTask { @MainActor in await self.resolveCandidate(option, index: index) }
                next += 1
            }
            while let resolved = await group.next() {
                guard requestID == request, !Task.isCancelled else {
                    group.cancelAll()
                    return false
                }
                let option = candidates[resolved.index]
                if await playResolved(resolved, option: option, preferred: preferred,
                                      position: position, autoplay: autoplay, request: request) {
                    group.cancelAll()
                    return true
                }
                if next < candidates.count, requestID == request, !Task.isCancelled {
                    let index = next
                    let option = candidates[index]
                    group.addTask { @MainActor in await self.resolveCandidate(option, index: index) }
                    next += 1
                }
            }
            return false
        }
    }

    private func tryCandidates(_ preferred: PlaybackOption, position: Double, autoplay: Bool,
                               request: UUID, allowOtherVoices: Bool,
                               preferExactFirst: Bool = true, onlyPreferred: Bool = false, rankFallbacks: Bool = false) async {
        var candidates = playbackCandidates(preferred: preferred, options: onlyPreferred ? [preferred] : options,
                                            failedIDs: failedOptionIDs, allowOtherVoices: allowOtherVoices)
        // Keep the user's explicit/history choice ahead of alternatives.
        // On initial automatic selection, a direct URL needs no discovery;
        // otherwise race the first available group instead of waiting serially.
        if let first = candidates.first, preferExactFirst || first.engine == .directMedia {
            candidates.removeFirst()
            let resolved = await resolveCandidate(first, index: 0)
            if await playResolved(resolved, option: first, preferred: preferred,
                                  position: position, autoplay: autoplay, request: request) { return }
        }
        guard requestID == request, !Task.isCancelled else { return }
        if rankFallbacks {
            let preferences = priorities
            candidates = preferences.ordered(candidates)
            while let first = candidates.first {
                let tier = Array(candidates.prefix { preferences.rank($0) == preferences.rank(first) })
                if await tryParallelCandidates(tier, preferred: preferred, position: position,
                                               autoplay: autoplay, request: request) { return }
                guard requestID == request, !Task.isCancelled else { return }
                candidates.removeFirst(tier.count)
            }
        }
        let same = candidates.filter { $0.voiceKey == preferred.voiceKey }
        // When a studio has alternate native variants, exhaust those before
        // switching to a different studio. A failed provider is not a failed voice.
        let hasStudioAlternatives = options.filter { $0.isNative && $0.voiceKey == preferred.voiceKey }.count > 1
        if preferExactFirst || hasStudioAlternatives {
            if await tryParallelCandidates(same, preferred: preferred, position: position,
                                           autoplay: autoplay, request: request) { return }
            candidates.removeAll { $0.voiceKey == preferred.voiceKey }
        }
        guard requestID == request, !Task.isCancelled else { return }
        if await tryParallelCandidates(candidates, preferred: preferred, position: position,
                                       autoplay: autoplay, request: request) { return }
        guard requestID == request, !Task.isCancelled else { return }
        player.pause()
        player.replaceCurrentItem(with: nil)
        selectedOption = nil
        let details = options.compactMap { option -> String? in
            guard let code = optionFailures[option.id] else { return nil }
            return "\(option.studio) · \(option.providerID.rawValue) · \(option.qualityLabel): \(code)"
        }
        let providers = Set(options.map { $0.providerID.rawValue }).sorted().joined(separator: ", ")
        let discovery = provider.discoveryDiagnostics.prefix(4).joined(separator: "\n")
        error = "Не удалось открыть ни один из проверенных вариантов. Выберите другую озвучку или повторите проверку."
            + "\nПолучены потоки: " + (providers.isEmpty ? "нет" : providers)
            + (discovery.isEmpty ? "" : "\n" + discovery)
            + (details.isEmpty ? "" : "\n" + details.prefix(4).joined(separator: "\n"))
    }

    private static func failureCode(_ error: Error) -> String {
        let failure = error as NSError
        if failure.domain == "CVH.RegionUnavailable" { return "CVH вернул пустой плейлист с флагом 5; источник сообщает о недоступности" }
        // Intentionally omit localized descriptions, URL query strings, and credentials.
        return "\(failure.domain) (\(failure.code))"
    }

    func closePlayer() {
        silence.end()
        manualChoice = nil
        saveProgress()
        requestID = UUID()
        pendingStart = false
        startupTask?.cancel()
        startupTask = nil
        resetMediaQualities()
        launchFromCatalogTask?.cancel()
        launchFromCatalogTask = nil
        loading = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        embeddedURL = nil
        showingPlayer = false
    }

    func stop() {
        closePlayer()
        catalogRequest = UUID()
        catalogLoading = false
        voiceRequest = UUID()
        voiceTask?.cancel()
        voiceTask = nil
        voiceEpisode = nil
        voiceResults = []
    }

    @ObservationIgnored private var lastSave: (item: ObjectIdentifier, second: Int, duration: Int)?

    func saveProgress() {
        guard let id = historyID, let episode = selectedEpisode, let option = selectedOption,
              !loading, player.currentItem?.status == .readyToPlay else { return }
        let seconds = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard let item = player.currentItem, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return }
        let stamp = (ObjectIdentifier(item), Int(seconds), duration.isFinite && duration > 0 && duration < Double(Int.max) ? Int(duration) : 0)
        if let lastSave, lastSave == stamp { return }
        lastSave = stamp
        lastKnownPosition = seconds
        let episodeID = historyEpisodeID(episode)
        var completed = history.progress(for: id)?.completedEpisodeIDs ?? []
        let watched = duration.isFinite && duration > 0 && seconds / duration >= 0.9
        if watched && !completed.contains(episodeID) { completed.append(episodeID) }
        let yummyID: String?
        let path: String?
        switch source {
        case .yummy(let title): yummyID = String(title.id); path = title.alias
        case .animeGo(let title): yummyID = nil; path = title.path
        case .aniLiberty: yummyID = nil; path = nil
        }
        var genres = (provider as? CatalogPlaybackProvider)?.recommendationGenres
        if !source.suggestion.genres.isEmpty { genres = source.suggestion.genres }
        history.save(WatchProgress(releaseID: id, title: presentation.title,
                                   poster: presentation.posterURL?.absoluteString,
                                   episodeID: episodeID, episodeNumber: episode.number,
                                   position: seconds, duration: duration.isFinite ? duration : 0,
                                   voice: savedName(option), completedEpisodeIDs: completed, updatedAt: Date(),
                                   source: yummyID == nil ? nil : "YummyAnime", sourceID: yummyID,
                                   titleYear: presentation.year, shikimoriID: shikimoriID, remotePath: path, genreNames: genres))
        history.outbox?.enqueue(option.historyOption(in: episode.options), releaseID: id, episodeID: episodeID, seconds: seconds,
                       duration: duration, watched: completed.contains(episodeID))
    }

    private func savedName(_ option: PlaybackOption) -> String? { option.historyVoice }

}

struct UnifiedSourceDetailView: View {

    @State private var session: PlaybackSession
    let onBack: () -> Void
    let autoStart: Bool
    @State private var returnsToHistory: Bool
    @State private var scheduleID: Int?
    @State private var continuations: [SeasonContinuation] = []
    @State private var seasonChange: Task<Void, Never>?
    var onLibraryPage: ((LibraryPage) -> Void)?
    var onRecommendation: ((SearchSuggestion) -> Void)?
    @State private var recommendations = RecommendationResults()
    @State private var franchises: [Int: [Franchise]] = [:]
    @State private var directoryUnavailable = false
    @State private var retryDirectory = 0
    @State private var confirmHistoryReset = false

    init(source: CatalogPlaybackSource, autoStart: Bool = false, returnsToHistory: Bool = false,
         animeGo: AnimeGoTitle? = nil, yummy: YummyTitle? = nil, liberty: Release? = nil, onLibraryPage: ((LibraryPage) -> Void)? = nil,
         onRecommendation: ((SearchSuggestion) -> Void)? = nil, onBack: @escaping () -> Void) {
        _session = State(initialValue: PlaybackSession(source: source, provider: CatalogPlaybackProvider(animeGo: animeGo, yummy: yummy, liberty: liberty), autoStart: autoStart))
        self.onLibraryPage = onLibraryPage
        self.onRecommendation = onRecommendation
        self.autoStart = autoStart
        _returnsToHistory = State(initialValue: returnsToHistory)
        _scheduleID = State(initialValue: source.metadata.shikimoriID ?? liberty?.shikimori?.id ?? yummy?.remoteIDs?.shikimoriID)
        self.onBack = onBack
    }

    var body: some View {
        Group {
            if session.showingPlayer {
                UnifiedPlaybackView(session: session, continuations: continuations, changingSeason: seasonChange != nil,
                                    onSeason: switchSeason, onLibraryPage: { page in
                    session.closePlayer()
                    if let onLibraryPage { onLibraryPage(page) } else { onBack() }
                }, onShowRelease: showRelease)
                .id(ObjectIdentifier(session))
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button(action: onBack) { Label("Назад", systemImage: "chevron.left") }
                            .buttonStyle(.plain)
                        Spacer()
                        EmptyView()
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 8)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            UniversalTitleHeader(content: session.presentation, bookmark: session.bookmark,
                                                 releaseStatus: session.releaseStatus, schedule: session.releaseSchedule)
                            if session.isAnnouncement {
                                Label(session.premiereLabel, systemImage: "calendar").foregroundStyle(SmotriTheme.muted)
                            } else if session.awaitingMovieVideo {
                                Label("Фильм вышел · Ожидается видео", systemImage: "clock")
                                    .foregroundStyle(SmotriTheme.muted)
                            } else {
                            HStack {
                                Button { Task { await session.openPreferredEpisode() } } label: { Label("Смотреть", systemImage: "play.fill") }
                                    .buttonStyle(LibrixButtonStyle())
                                    .disabled(session.loading || session.playableEpisodes.isEmpty)
                                Text("Просмотрено \(session.completedEpisodeIDs.count) из \(session.playableEpisodes.count)").foregroundStyle(.secondary)
                            }
                            }
                            if continuations.count > 1, let onRecommendation {
                                RelatedReleaseCards(seasons: continuations, open: onRecommendation)
                            } else if directoryUnavailable {
                                Button { retryDirectory += 1 } label: {
                                    Label("Повторить загрузку сезонов", systemImage: "arrow.clockwise")
                                }.buttonStyle(LibrixButtonStyle())
                            }
                            if session.isAnnouncement || session.awaitingMovieVideo {
                                EmptyView()
                            } else if session.discoveringVoices && session.episodes.isEmpty {
                                ProgressView("Загрузка серий…")
                            } else if let error = session.error, session.episodes.isEmpty {
                                ContentUnavailableView("Не удалось загрузить серии",
                                                       systemImage: "exclamationmark.triangle",
                                                       description: Text(session.playbackErrorSummary ?? error))
                                Button("Повторить") { Task { await session.load() } }
                            } else {
                                UnifiedEpisodeList(episodes: session.displayedEpisodes,
                                                   selectedID: session.selectedEpisode?.id,
                                                   upcomingEpisodes: session.upcomingEpisodes,
                                                   completedIDs: session.completedEpisodeIDs,
                                                   episodeProgress: session.episodeProgress,
                                                   onResetHistory: { confirmHistoryReset = true },
                                                   canResetHistory: session.titleProgress != nil && !session.loading) { episode in
                                    Task { await session.open(episode) }
                                }
                            }
                            if let onRecommendation {
                                RecommendationShelf(model: recommendations, source: session.source.suggestion) { item, _ in
                                    onRecommendation(item)
                                }
                            }
                        }
                        .padding(28)
                        .frame(maxWidth: 1200, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .background(SmotriTheme.background)
        .confirmationDialog("Сбросить историю просмотра этого тайтла?", isPresented: $confirmHistoryReset, titleVisibility: .visible) {
            Button("Сбросить историю", role: .destructive) { session.resetTitleHistory() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Отметки и позиции всех серий этого тайтла в Smotri будут удалены. Озвучка, избранное и история на сервере не изменятся.")
        }
        .background(EscapeKeyHandler(action: escape))
        .background(BackSwipeHandler(enabled: true, action: goBack))
        .task(id: directoryKey) { await loadDirectory(for: session) }
        .task {
            if session.source.announced {
                session.closePlayer()
                AnnouncementIndex.shared.record(session.source.suggestion)
                if case .yummy(let title) = session.source, let detail = try? await YummyAnime.shared.detail(for: title),
                   let timestamp = detail.airing?.next_date, timestamp > 0 {
                    AnnouncementIndex.shared.record(.yummy(detail), date: Date(timeIntervalSince1970: timestamp)
                        .formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU"))))
                }
            } else if autoStart {
                await session.startPlaybackFromHistory()
            } else {
                await session.load()
            }
        }
        .task(id: ObjectIdentifier(session)) {
            while !Task.isCancelled {
                await session.loadReleaseSchedule(knownID: scheduleID)
                try? await Task.sleep(for: .seconds(300))
            }
        }
        .task(id: session.showingPlayer) {
            guard !session.showingPlayer else { return }
            await session.loadDescription()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                session.saveProgress()
            }
        }
        .onReceive(session.player.publisher(for: \.timeControlStatus).removeDuplicates().receive(on: RunLoop.main)) { status in
            if status == .paused, session.player.timeControlStatus == .paused { session.saveProgress() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            session.saveProgress()
        }
        .onDisappear { seasonChange?.cancel(); session.stop() }
    }

    private var directoryKey: String {
        [String(describing: ObjectIdentifier(session)), String(session.linkedRelease?.id ?? 0),
         String(session.shikimoriID ?? 0), session.linkedAnimeGo?.path ?? "",
         String(session.isAnnouncement), String(retryDirectory)].joined(separator: "|")
    }

    private func loadDirectory(for current: PlaybackSession) async {
        var rows: [SeasonContinuation] = []
        var failed = false
        var succeeded = false
        directoryUnavailable = false
        if let release = current.linkedRelease {
            do {
                let items: [Franchise]
                if let cached = franchises[release.id] { items = cached }
                else { items = try await AniAPI.fetch("/anime/franchises/release/\(release.id)") }
                guard !Task.isCancelled, current === session else { return }
                franchises[release.id] = items
                rows = SeasonContinuation.directory(current: release, franchises: items)
                for link in rows where link.source.announced {
                    AnnouncementIndex.shared.record(link.source.suggestion)
                }
                continuations = rows
                succeeded = true
            } catch {
                guard !Task.isCancelled, current === session else { return }
                failed = true
            }
        }
        var anime = current.linkedAnimeGo
        if anime == nil, current.isAnnouncement, let year = current.source.metadata.year, year > 0 {
            let titles = try? await AnimeGoSearch.search(current.source.metadata.title)
            guard !Task.isCancelled, current === session else { return }
            anime = uniqueMatch(titles ?? []) {
                current.source.metadata.confirmsIdentity(with: CatalogTitleMetadata($0))
            }
        }
        if let anime {
            do {
                let details = try await AnimeGoSearch.page(for: anime)
                guard !Task.isCancelled, current === session else { return }
                if current.isAnnouncement {
                    AnnouncementIndex.shared.transferPremiere(from: anime, to: current.source.suggestion)
                }
                rows = SeasonContinuation.addingAnimeGo(details.seasons, to: rows, current: current.source)
                continuations = rows
                succeeded = true
            } catch {
                guard !Task.isCancelled, current === session else { return }
                failed = true
            }
        }
        if YummyAnime.shared.hasKey,
           let (anchor, order) = try? await YummyAnime.shared.viewingOrder(for: current.source, knownID: current.bookmark.yummyID) {
            guard !Task.isCancelled, current === session else { return }
            var resolved = order
            // Viewing order omits aliases. Check alternate titles for same-year ONA specials.
            for index in order.indices where order[index].type?.alias == "ona" && order[index].id != anchor {
                let title = order[index]
                let metadata = CatalogTitleMetadata(title)
                guard !rows.contains(where: { $0.source.metadata.confirmsIdentity(with: metadata) }),
                      rows.contains(where: { !$0.isCurrent && $0.source.metadata.year == title.year &&
                          $0.source.metadata.provider != .yummy }) else { continue }
                if let detail = try? await YummyAnime.shared.detail(for: title) { resolved[index] = detail }
                guard !Task.isCancelled, current === session else { return }
            }
            rows = SeasonContinuation.addingViewingOrder(resolved, anchor: anchor, current: current.source, to: rows)
            continuations = rows
        }
        if let id = current.shikimoriID ?? scheduleID,
           rows.count < 2 || !rows.contains(where: \.automatic) || YummyAnime.shared.hasKey {
            do {
                let more = try await SeasonContinuation.supplement(id: id, current: current.source, rows: rows)
                guard !Task.isCancelled, current === session else { return }
                rows = more
                succeeded = true
            } catch {
                guard !Task.isCancelled, current === session else { return }
                failed = true
            }
        }
        guard current === session, !Task.isCancelled else { return }
        continuations = rows
        directoryUnavailable = failed && !succeeded && rows.isEmpty
    }

    private func switchSeason(_ choice: SeasonContinuation) {
        guard seasonChange == nil, !session.loading, session.showingPlayer,
              !choice.isCurrent, choice.available else { return }
        let previous = session
        let episodeID = previous.selectedEpisode?.id
        seasonChange = Task { @MainActor in
            defer { seasonChange = nil }
            let next = PlaybackSession(source: choice.source)
            await next.load()
            guard !Task.isCancelled, session === previous, previous.showingPlayer,
                  previous.selectedEpisode?.id == episodeID else { next.stop(); return }
            guard let first = choice.firstEpisode(in: next.playableEpisodes, after: previous.source.metadata,
                                                   finalNumber: previous.playableEpisodes.map(\.number).max()) else {
                next.stop()
                previous.playbackNotice = "Первая серия этого сезона пока недоступна."
                return
            }
            next.inheritPlayback(from: previous)
            previous.stop()
            continuations = []
            scheduleID = choice.source.metadata.shikimoriID
            next.showingPlayer = true
            session = next
            await next.open(first)
        }
    }

    private func escape() {
        if let window = NSApplication.shared.keyWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            goBack()
        }
    }

    private func goBack() {
        if session.showingPlayer {
            closePlayback()
        } else {
            onBack()
        }
    }

    private func closePlayback() {
        seasonChange?.cancel()
        let returnToOrigin = returnsToHistory || (autoStart && session.episodes.isEmpty)
        session.closePlayer()
        if returnToOrigin { onBack() }
    }

    private func showRelease() {
        seasonChange?.cancel()
        returnsToHistory = false
        session.closePlayer()
    }
}

private struct RelatedReleaseCards: View {
    let seasons: [SeasonContinuation]
    let open: (SearchSuggestion) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(seasons.allSatisfy(\.isSeries) ? "Сезоны и части" : "Связанные релизы").font(.headline)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(seasons) { item in
                            Button { if !item.isCurrent { open(item.source.suggestion) } } label: {
                                card(item)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title)
                            .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
                            .help(item.isCurrent ? "Текущий тайтл" : item.title)
                            .id(item.id)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .onAppear {
                    if let id = seasons.first(where: \.isCurrent)?.id { reader.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func card(_ item: SeasonContinuation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CachedPoster(poster: PosterReference(item.source.metadata)) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                SmotriTheme.button.overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
            .frame(width: 124, height: 176)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                if item.isCurrent { RoundedRectangle(cornerRadius: 5).strokeBorder(SmotriTheme.accent, lineWidth: 3) }
            }
            .overlay(alignment: .bottomLeading) {
                if item.isCurrent || item.source.announced {
                    Text(item.isCurrent ? "Выбрано" : "Анонс")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 22)
                        .background(item.isCurrent ? SmotriTheme.accent : SmotriTheme.button, in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }
            if case .yummy(let movie) = item.source, movie.type?.alias == "movie" {
                Text("Фильм").font(.system(size: 12, weight: .semibold))
            } else if let subtitle = item.subtitle(in: seasons) {
                Text(subtitle).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            Text(item.subtitle(in: seasons)?.contains("Часть") == true ? item.cardTitle : item.title)
                .font(.system(size: 12)).foregroundStyle(SmotriTheme.muted)
                .lineLimit(4).truncationMode(.tail).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 124, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct UnifiedPlaybackView: View {
    let session: PlaybackSession
    let continuations: [SeasonContinuation]
    let changingSeason: Bool
    let onSeason: (SeasonContinuation) -> Void
    var onLibraryPage: ((LibraryPage) -> Void)? = nil
    let onShowRelease: () -> Void
    @State private var showingVoices = false
    @State private var showingQualities = false
    @State private var measuredResolution: (item: ObjectIdentifier, height: Int)?

    private var displayedQuality: Int? {
        if let height = session.selectedMediaQuality?.height ?? session.selectedOption?.quality {
            return height
        }
        guard let item = session.player.currentItem, let measuredResolution,
              measuredResolution.item == ObjectIdentifier(item) else { return nil }
        return measuredResolution.height
    }

    var body: some View {
        UnifiedPlayerScreen(player: session.player, loading: session.loading || changingSeason,
                            keepsToolbarVisible: showingVoices || showingQualities, error: session.playbackDiagnosticReport,
                            opening: session.selectedSkipMarkers.opening,
                            ending: session.selectedSkipMarkers.ending,
                            skipTimingsVerified: session.selectedSkipMarkersVerified,
                            episodes: session.displayedEpisodes, selectedEpisodeID: session.selectedEpisode?.id,
                            upcomingEpisodes: session.upcomingEpisodes,
                            completedEpisodeIDs: session.completedEpisodeIDs, episodeProgress: session.episodeProgress,
                            title: session.presentation.title,
                            poster: session.presentation.poster,
                            notice: session.playbackNotice,
                            errorSummary: session.playbackErrorSummary,
                            onRetry: { Task { await session.retryUnavailable() } },
                            onRetryStream: { Task { await session.retryUnavailable(voiceKey: session.selectedOption?.voiceKey, resume: true) } },
                            onAlternative: session.hasAlternative ? { Task { await session.recoverFailedItem(force: true) } } : nil,
                            playbackWebsite: session.playbackWebsite,
                            onLibraryPage: onLibraryPage,
                            onEpisode: { episode in Task { await session.open(episode) } },
                            seasons: continuations.filter(\.isSeries), canContinueSeason: session.releaseStatus != .ongoing,
                            onSeason: onSeason,
                            onBack: onShowRelease) {
            HStack(spacing: SmotriTheme.playerControlSpacing) {
                Button { showingVoices.toggle() } label: {
                    Image(systemName: "waveform").font(.system(size: 20))
                }
                .help(session.selectedOption?.studio ?? "Озвучка")
                .accessibilityLabel("Озвучка")
                .popover(isPresented: $showingVoices, arrowEdge: .top) { voicePopover }

                if session.selectedVoiceGroup != nil || showingQualities {
                    Button { showingQualities.toggle() } label: {
                        if let displayedQuality {
                            Text(displayedQuality >= 720 ? "HD" : "SD")
                                .font(.system(size: 11, weight: .black))
                        } else {
                            Image(systemName: "play.rectangle").font(.system(size: 17))
                        }
                    }
                    .help(session.selectedMediaQuality?.label ?? "Плеер и качество")
                    .accessibilityLabel("Плеер и качество")
                    .accessibilityValue(displayedQuality.map { "\($0)p" } ?? "")
                    .disabled(session.selectedVoiceGroup == nil)
                    .popover(isPresented: $showingQualities, arrowEdge: .top) {
                        qualityOptions.padding(12).frame(width: 290)
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                if let item = session.player.currentItem,
                   let height = Int(exactly: item.presentationSize.height.rounded()), height > 0 {
                    let identifier = ObjectIdentifier(item)
                    if measuredResolution?.item != identifier || measuredResolution?.height != height {
                        measuredResolution = (identifier, height)
                    }
                } else if measuredResolution != nil {
                    measuredResolution = nil
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var voicePopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Озвучка").font(.headline)
            if session.discoveringVoices {
                ProgressView("Загрузка озвучек…").controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(session.visibleVoiceGroups) { group in
                        if let option = session.preferredOption(for: group) {
                            choiceRow(group.name, selected: session.selectedOption?.voiceKey == group.id) {
                                Task { await session.select(option) }
                            }
                            .disabled(session.loading)
                        } else {
                            let detail = session.voiceFailureDetail(for: group) ?? "Источник недоступен"
                            if group.variants.contains(where: \.isNative) {
                                Button {
                                    Task { await session.retryUnavailable(voiceKey: group.id) }
                                } label: {
                                    Label(group.name, systemImage: "arrow.clockwise").help(detail)
                                }
                                .disabled(session.loading || session.discoveringVoices)
                            } else {
                                Label(group.name, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(.secondary)
                                    .help(detail)
                            }
                        }
                    }
                    if session.visibleVoiceGroups.isEmpty, !session.discoveringVoices {
                        Text("Нет доступных озвучек").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.top)
            .frame(maxHeight: 260)

            if session.unavailableVoiceCount > 0 {
                Toggle("Показать недоступные (\(session.unavailableVoiceCount))", isOn: Binding(
                    get: { session.showUnavailableVoices },
                    set: { session.showUnavailableVoices = $0 }
                ))
            }
            Divider()
            Button("Обновить список") { Task { await session.retryUnavailable() } }
                .disabled(session.loading || session.discoveringVoices)
            Button("Скопировать диагностику") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.completeDiagnosticReport, forType: .string)
            }
        }
        .padding(12)
        .frame(width: 290)
    }

    private var qualityOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selected = session.selectedVoiceGroup {
                Text("Плеер и качество").font(.headline)
                if session.discoveringQualities {
                    ProgressView("Загрузка качеств…").controlSize(.small)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(nativePlayerMenuGroups(for: session.voiceGroups, selected: selected,
                                                       failedIDs: session.failedOptionIDs,
                                                       verifiedIDs: session.verifiedOptionIDs)) { group in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).font(.subheadline).foregroundStyle(.secondary)
                                ForEach(group.variants) { playerRows(for: $0) }
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
    }

    @ViewBuilder
    private func playerRows(for option: PlaybackOption) -> some View {
        let isSelected = session.selectedOption?.id == option.id
        let player = option.playerName == option.providerID.rawValue
            ? option.playerName : option.providerID.rawValue + " · " + option.playerName
        choiceRow(player + " · " + option.qualityLabel,
                  selected: isSelected && session.selectedMediaQuality == nil) {
            Task {
                if isSelected { await session.selectMediaQuality(nil) }
                else { await session.select(option, exact: true) }
            }
        }
        .disabled(session.loading || session.failedOptionIDs.contains(option.id))
        if isSelected {
            ForEach(session.mediaQualities) { quality in
                choiceRow(player + " · " + quality.label,
                          selected: session.selectedMediaQuality?.id == quality.id) {
                    Task { await session.selectMediaQuality(quality) }
                }
                .disabled(session.loading)
            }
        }
    }

    private func choiceRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark") }
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

}


/// Include discovery even when playback never obtained a native option.
func makePlaybackDiagnosticReport(error: String, discovery: [String], providers: String,
                                  optionCount: Int) -> String {
    let details = [
        "Нативных вариантов: \(optionCount)",
        "Источники: " + (providers.isEmpty ? "нет" : providers),
        "Маршрут AVPlayer: системный"
    ] + discovery
    var seen = Set<String>()
    return (error.components(separatedBy: "\n") + details)
        .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "\n")
}
